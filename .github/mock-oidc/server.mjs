// Mock OpenID provider for the "Mobile Auth Mock Sign-In" workflow.
//
// A stock oidc-provider with one registered client and one fixed account. The
// login page has a single button, so the UI test needs no typing, and consent
// is granted without a page. Everything comes from the environment: the
// workflow generates the client secret, cookie key and TLS material per run.
import { readFileSync } from 'node:fs';
import { createServer } from 'node:https';
import Provider from 'oidc-provider';

const env = (name) => {
  const value = process.env[name];
  if (!value) throw new Error(`${name} is required`);
  return value;
};

const issuer = env('MOCK_OIDC_ISSUER');
const port = Number(env('MOCK_OIDC_PORT'));
const account = {
  sub: 'mock-user-1',
  email: 'mock.user@example.test',
  email_verified: true,
  name: 'Mock User',
  preferred_username: 'mockuser',
};

const provider = new Provider(issuer, {
  clients: [
    {
      client_id: env('MOCK_OIDC_CLIENT_ID'),
      client_secret: env('MOCK_OIDC_CLIENT_SECRET'),
      redirect_uris: [env('MOCK_OIDC_REDIRECT_URI')],
      grant_types: ['authorization_code'],
      response_types: ['code'],
    },
  ],
  cookies: { keys: [env('MOCK_OIDC_COOKIE_KEY')] },
  features: { devInteractions: { enabled: false } },
  claims: {
    openid: ['sub'],
    email: ['email', 'email_verified'],
    profile: ['name', 'preferred_username'],
  },
  findAccount: async (_ctx, id) => ({
    accountId: id,
    claims: async () => ({ ...account, sub: id }),
  }),
  interactions: { url: (_ctx, interaction) => `/interaction/${interaction.uid}` },
});

const page = (uid) => `<!doctype html>
<html lang="en"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>Mock Identity Provider</title></head>
<body style="font-family: -apple-system, sans-serif; padding: 32px">
<h1>Mock Identity Provider</h1>
<p>Test sign-in. No real account is involved.</p>
<form method="post" action="/interaction/${uid}/login">
<button type="submit" style="font-size: 22px; padding: 14px 24px">Sign in as Mock User</button>
</form></body></html>`;

async function interaction(req, res, isLoginPost) {
  const details = await provider.interactionDetails(req, res);
  if (details.prompt.name === 'login') {
    if (!isLoginPost) {
      res.writeHead(200, { 'content-type': 'text/html; charset=utf-8' }).end(page(details.uid));
      return;
    }
    await provider.interactionFinished(req, res, { login: { accountId: account.sub } });
    return;
  }
  // Consent: grant what the client asked for without showing a page.
  const { session, params, prompt } = details;
  const grant = details.grantId
    ? await provider.Grant.find(details.grantId)
    : new provider.Grant({ accountId: session.accountId, clientId: params.client_id });
  if (prompt.details.missingOIDCScope) grant.addOIDCScope(prompt.details.missingOIDCScope.join(' '));
  if (prompt.details.missingOIDCClaims) grant.addOIDCClaims(prompt.details.missingOIDCClaims);
  const grantId = await grant.save();
  await provider.interactionFinished(
    req,
    res,
    { consent: details.grantId ? {} : { grantId } },
    { mergeWithLastSubmission: true },
  );
}

const oidc = provider.callback();
createServer(
  { key: readFileSync(env('MOCK_OIDC_TLS_KEY')), cert: readFileSync(env('MOCK_OIDC_TLS_CERT')) },
  (req, res) => {
    const match = new URL(req.url, issuer).pathname.match(/^\/interaction\/[^/]+(\/login)?$/);
    if (!match) return oidc(req, res);
    interaction(req, res, req.method === 'POST' && Boolean(match[1])).catch((error) => {
      console.error('[mock-oidc] interaction failed', error);
      if (!res.headersSent) res.writeHead(500).end('interaction failed');
    });
  },
).listen(port, () => console.log(`[mock-oidc] ${issuer} ready`));
