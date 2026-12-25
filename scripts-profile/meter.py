# Same meter and same test server in both builds.
import sys
root=sys.argv[1]; p=root+'/LibreChat/App/UIPreviewFixture.swift'; s=open(p).read()
a='lines += "\\(Date().timeIntervalSince1970) \\(now - lastUpdate)\\n"'
assert s.count(a)==1
s=s.replace(a,'lines += "\\(Date().timeIntervalSince1970) \\(now - lastUpdate) \\(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID))\\n"')
if '/api/files/speech/config/get' not in s:
    b='            case "/api/files", "/api/files/catalog":'
    assert s.count(b)==1
    s=s.replace(b,'            case "/api/files/speech/config/get":\n                return (200, ["sttExternal": false, "ttsExternal": true] as [String: Any])\n'+b)
open(p,'w').write(s)
