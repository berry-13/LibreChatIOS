// In-memory MongoDB for the "Mobile Auth Mock Sign-In" workflow, seeded with
// the one existing LibreChat user that matches the mock identity provider's
// account, plus one conversation the UI test looks for after sign-in.
// Run from the LibreChat checkout's dependencies (NODE_PATH), after the
// workspace packages are built. Stays alive until the job ends.
const mongoose = require('mongoose');
const { MongoMemoryServer } = require('mongodb-memory-server');
const { createModels } = require('@librechat/data-schemas');

const issuer = process.env.MOCK_OIDC_ISSUER;
const port = Number(process.env.MOCK_MONGO_PORT);

(async () => {
  const mongod = await MongoMemoryServer.create({ instance: { port, ip: '127.0.0.1' } });
  await mongoose.connect(`${mongod.getUri()}LibreChat`);
  const { User, Conversation, Message } = createModels(mongoose);
  const user = await User.create({
    name: 'Mock User',
    username: 'mockuser',
    email: 'mock.user@example.test',
    emailVerified: true,
    provider: 'openid',
    openidId: 'mock-user-1',
    openidIssuer: issuer,
    role: 'USER',
  });
  const conversationId = '00000000-0000-4000-8000-0000000000a1';
  const common = { user: user._id.toString(), conversationId };
  await Conversation.create({ ...common, title: 'Mock Seed Chat', endpoint: 'openAI', model: 'mock' });
  await Message.create({
    ...common,
    messageId: '00000000-0000-4000-8000-0000000000b1',
    sender: 'User',
    text: 'Seeded by the mock sign-in workflow',
    isCreatedByUser: true,
  });
  console.log(`[local-mongo] ${mongod.getUri()} seeded user ${user.email}`);
})().catch((error) => {
  console.error('[local-mongo] failed', error);
  process.exit(1);
});
