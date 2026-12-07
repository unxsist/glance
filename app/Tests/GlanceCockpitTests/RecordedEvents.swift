// Recorded from a real OpenCode 2.4.5 server (`opencode serve`, sandboxed
// state, model opencode/deepseek-v4.1-flash-free) with
// `curl -N -u opencode:PW /api/event`. Trimmed: paths and user names
// replaced, strings cut at 240 characters, instruction hashes dropped.
// Runs, in order: a failed run (provider region error), a shell call, a
// shell permission approved once, a question answered, an interrupted
// `sleep`, a question cancelled, a subagent (child session), and a session
// driven by glance-watch (permission, question, dismiss, queue, interrupt).
// To re-record: `glance-watch --raw watch` prints one payload per line.

enum RecordedEvents {
    static let sse = #"""
data: {"id":"evt_251ced0b8001KdBjLImlYM8xMf","type":"server.connected","data":{"stream":"3426aa2e-2c2a-4325-8252-9f2c20ef9891"}}

: heartbeat

data: {"id":"evt_251cee2260014j0HQ3PZPeOEST","created":1796668842534,"type":"session.created","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae311ddbffehzpccw4RBz6mgD","slug":"lucky-nebula","version":"2.4.5","projectID":"d83ecffe50f33523d8b601cdf9c84aa357f16023","location":{"directory":"/home/dev/demo"},"subpath":"","title":"x","agent":"build"},"durable":{"aggregateID":"ses_dae311ddbffehzpccw4RBz6mgD","seq":0,"version":1}}

data: {"id":"evt_251cee2310012mrvms4qqWTtHt","created":1796668842545,"type":"session.created","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae311dd0ffe1MEVWMp195576X","slug":"crisp-star","version":"2.4.5","projectID":"d83ecffe50f33523d8b601cdf9c84aa357f16023","location":{"directory":"/home/dev/demo"},"subpath":"","agent":"build"},"durable":{"aggregateID":"ses_dae311dd0ffe1MEVWMp195576X","seq":0,"version":1}}

data: {"id":"evt_251cee24a001uVwjZMIWsGaO19","created":1796668842570,"type":"session.renamed","data":{"sessionID":"ses_dae311dd0ffe1MEVWMp195576X","title":"Glance probe"},"durable":{"aggregateID":"ses_dae311dd0ffe1MEVWMp195576X","seq":1,"version":1}}

data: {"id":"evt_251cf0336001DYrysdsd68frMG","created":1796668850998,"type":"session.permissions","data":{"sessionID":"ses_dae311dd0ffe1MEVWMp195576X","permissions":[{"action":"bash","resource":"*","effect":"ask"}]},"durable":{"aggregateID":"ses_dae311dd0ffe1MEVWMp195576X","seq":2,"version":1}}

data: {"id":"evt_251cf0343001r3wRhHpCbR5gcC","created":1796668851011,"type":"session.inbox.enqueued","location":{"directory":"/home/dev/demo"},"data":{"inboxID":"msg_251cf0341001b9Znq4wfs5Cxer","sessionID":"ses_dae311dd0ffe1MEVWMp195576X","item":{"type":"user","payload":{"text":"Use the bash tool to run `ls -la` in the project, then tell me in one sentence what files exist."},"delivery":"steer"}},"durable":{"aggregateID":"ses_dae311dd0ffe1MEVWMp195576X","seq":3,"version":1}}

data: {"id":"evt_251cf0346001m1J1X2p3h5a8Qk","created":1796668851014,"type":"session.execution.started","data":{"sessionID":"ses_dae311dd0ffe1MEVWMp195576X"},"durable":{"aggregateID":"ses_dae311dd0ffe1MEVWMp195576X","seq":4,"version":1}}

data: {"id":"evt_251cf0352001AqebHifDDPHQoy","created":1796668851026,"metadata":{"instructions":{"initial":true}},"type":"session.instructions.updated","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae311dd0ffe1MEVWMp195576X","delta":{}},"durable":{"aggregateID":"ses_dae311dd0ffe1MEVWMp195576X","seq":5,"version":2}}

data: {"id":"evt_251cf0354001TFvkhsIS8jpAIh","created":1796668851028,"type":"session.inbox.delivered","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae311dd0ffe1MEVWMp195576X","inboxID":"msg_251cf0341001b9Znq4wfs5Cxer"},"durable":{"aggregateID":"ses_dae311dd0ffe1MEVWMp195576X","seq":6,"version":1}}

data: {"id":"evt_251cf041a001ecZoLvivsguqtG","created":1796668851226,"type":"session.step.started","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae311dd0ffe1MEVWMp195576X","agent":"build","model":{"id":"tinsel-alpha-free","providerID":"opencode"},"assistantMessageID":"msg_251cf035f001uU39rjaYfjUkRg","snapshot":"5dadd1311caf60dbb1c640bf8060a87309319eee","started":1796668851043},"durable":{"aggregateID":"ses_dae311dd0ffe1MEVWMp195576X","seq":7,"version":1}}

data: {"id":"evt_251cf0421001jAQ4gsGZVhJTmK","created":1796668851233,"type":"session.step.failed","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae311dd0ffe1MEVWMp195576X","assistantMessageID":"msg_251cf035f001uU39rjaYfjUkRg","error":{"type":"provider.auth","message":"This model is not available in your country","status":403,"response":{"body":"{\"type\":\"error\",\"error\":{\"type\":\"RegionError\",\"message\":\"This model is not available in your country\"}}"}},"snapshot":"5dadd1311caf60dbb1c640bf8060a87309319eee","files":[]},"durable":{"aggregateID":"ses_dae311dd0ffe1MEVWMp195576X","seq":8,"version":1}}

data: {"id":"evt_251cf0424001RxdpMPP2qTp1va","created":1796668851236,"type":"session.execution.failed","data":{"sessionID":"ses_dae311dd0ffe1MEVWMp195576X","error":{"type":"provider.auth","message":"This model is not available in your country","status":403,"response":{"body":"{\"type\":\"error\",\"error\":{\"type\":\"RegionError\",\"message\":\"This model is not available in your country\"}}"}}},"durable":{"aggregateID":"ses_dae311dd0ffe1MEVWMp195576X","seq":9,"version":1}}

data: {"id":"evt_251cf7bfa0014DnjPrHHbwB7YP","created":1796668881914,"type":"session.created","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae308407ffeHlXSYoprOwGfAS","slug":"eager-otter","version":"2.4.5","projectID":"d83ecffe50f33523d8b601cdf9c84aa357f16023","location":{"directory":"/home/dev/demo"},"subpath":"","title":"try deepseek-v4.1-flash-free","agent":"build","model":{"id":"deepseek-v4.1-flash-free","providerID":"opencode"}},"durable":{"aggregateID":"ses_dae308407ffeHlXSYoprOwGfAS","seq":0,"version":1}}

data: {"id":"evt_251cf7c0a001lEhQCkdFD6qBDB","created":1796668881930,"type":"session.inbox.enqueued","location":{"directory":"/home/dev/demo"},"data":{"inboxID":"msg_251cf7c090019c9NIaEbwDLL8d","sessionID":"ses_dae308407ffeHlXSYoprOwGfAS","item":{"type":"user","payload":{"text":"Reply with just the word hello."},"delivery":"steer"}},"durable":{"aggregateID":"ses_dae308407ffeHlXSYoprOwGfAS","seq":1,"version":1}}

data: {"id":"evt_251cf7c0c001U0m0deZhpbxiG0","created":1796668881932,"type":"session.execution.started","data":{"sessionID":"ses_dae308407ffeHlXSYoprOwGfAS"},"durable":{"aggregateID":"ses_dae308407ffeHlXSYoprOwGfAS","seq":2,"version":1}}

data: {"id":"evt_251cf7c12001wZ66jwdT9YfiQS","created":1796668881938,"metadata":{"instructions":{"initial":true}},"type":"session.instructions.updated","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae308407ffeHlXSYoprOwGfAS","delta":{}},"durable":{"aggregateID":"ses_dae308407ffeHlXSYoprOwGfAS","seq":3,"version":2}}

data: {"id":"evt_251cf7c13001rAwHd6LbI3ncS7","created":1796668881939,"type":"session.inbox.delivered","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae308407ffeHlXSYoprOwGfAS","inboxID":"msg_251cf7c090019c9NIaEbwDLL8d"},"durable":{"aggregateID":"ses_dae308407ffeHlXSYoprOwGfAS","seq":4,"version":1}}

data: {"id":"evt_251cf86d9001TE9mcvCuhLlCn1","created":1796668884697,"type":"session.step.started","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae308407ffeHlXSYoprOwGfAS","agent":"build","model":{"id":"deepseek-v4.1-flash-free","providerID":"opencode","variant":"default"},"assistantMessageID":"msg_251cf7c17001VyNdGtUV8g91BL","snapshot":"5dadd1311caf60dbb1c640bf8060a87309319eee","started":1796668881947},"durable":{"aggregateID":"ses_dae308407ffeHlXSYoprOwGfAS","seq":5,"version":1}}

data: {"id":"evt_251cf86db001SSPlbBjosTO01X","created":1796668884699,"type":"session.step.first-token","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae308407ffeHlXSYoprOwGfAS","assistantMessageID":"msg_251cf7c17001VyNdGtUV8g91BL"},"durable":{"aggregateID":"ses_dae308407ffeHlXSYoprOwGfAS","seq":6,"version":1}}

data: {"id":"evt_251cf86dd00152grYSc3jwrubE","created":1796668884701,"type":"session.text.started","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae308407ffeHlXSYoprOwGfAS","assistantMessageID":"msg_251cf7c17001VyNdGtUV8g91BL","ordinal":0},"durable":{"aggregateID":"ses_dae308407ffeHlXSYoprOwGfAS","seq":7,"version":1}}

data: {"id":"evt_251cf86e0001VASt1YiQzQMbYS","created":1796668884704,"type":"session.text.delta","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae308407ffeHlXSYoprOwGfAS","assistantMessageID":"msg_251cf7c17001VyNdGtUV8g91BL","ordinal":0,"delta":"hello"}}

data: {"id":"evt_251cf86e0002DJUdVQ3xFL1rDJ","created":1796668884704,"type":"session.text.ended","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae308407ffeHlXSYoprOwGfAS","assistantMessageID":"msg_251cf7c17001VyNdGtUV8g91BL","ordinal":0,"text":"hello"},"durable":{"aggregateID":"ses_dae308407ffeHlXSYoprOwGfAS","seq":8,"version":1}}

data: {"id":"evt_251cf86e1001nU8cRutPsHwoHT","created":1796668884705,"type":"session.step.streamed","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae308407ffeHlXSYoprOwGfAS","assistantMessageID":"msg_251cf7c17001VyNdGtUV8g91BL"},"durable":{"aggregateID":"ses_dae308407ffeHlXSYoprOwGfAS","seq":9,"version":1}}

data: {"id":"evt_251cf86e3001f43oXcmZ0RnDKL","created":1796668884707,"type":"project.updated","location":{"directory":"/home/dev/demo"},"data":{"id":"d83ecffe50f33523d8b601cdf9c84aa357f16023","canonical":"/home/dev/demo","vcs":"git","time":{"created":1796668822352,"updated":1796668822352,"active":1796668884699},"sandboxes":[]}}

data: {"id":"evt_251cf86e8001WvdRMvpghDs0V7","created":1796668884712,"type":"session.step.ended","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae308407ffeHlXSYoprOwGfAS","assistantMessageID":"msg_251cf7c17001VyNdGtUV8g91BL","finish":"stop","rawFinish":"stop","tokens":{"input":7848,"output":3,"reasoning":0,"cache":{"read":1152,"write":0}},"cost":0,"snapshot":"5dadd1311caf60dbb1c640bf8060a87309319eee","files":[]},"durable":{"aggregateID":"ses_dae308407ffeHlXSYoprOwGfAS","seq":10,"version":1}}

data: {"id":"evt_251cf86ea00131vkK9tpbaOjZP","created":1796668884714,"type":"session.usage.updated","data":{"sessionID":"ses_dae308407ffeHlXSYoprOwGfAS","cost":0,"tokens":{"input":7848,"output":3,"reasoning":0,"cache":{"read":1152,"write":0}}}}

data: {"id":"evt_251cf86ed001kyDHJGmugGj3QD","created":1796668884717,"type":"session.execution.succeeded","data":{"sessionID":"ses_dae308407ffeHlXSYoprOwGfAS"},"durable":{"aggregateID":"ses_dae308407ffeHlXSYoprOwGfAS","seq":11,"version":1}}

data: {"id":"evt_251cf9f2b001lFzJtrqRhle5R4","created":1796668890923,"type":"session.created","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae3060e0ffewFpGjGYcE6r2UH","slug":"crisp-harbor","version":"2.4.5","projectID":"d83ecffe50f33523d8b601cdf9c84aa357f16023","location":{"directory":"/home/dev/demo"},"subpath":"","title":"Perm run","agent":"build","permissions":[{"action":"bash","resource":"*","effect":"ask"}],"model":{"id":"deepseek-v4.1-flash-free","providerID":"opencode"}},"durable":{"aggregateID":"ses_dae3060e0ffewFpGjGYcE6r2UH","seq":0,"version":1}}

data: {"id":"evt_251cf9f38001VwklsJUQkmV3k5","created":1796668890936,"type":"session.inbox.enqueued","location":{"directory":"/home/dev/demo"},"data":{"inboxID":"msg_251cf9f37001y2mSKh1K0G6mrF","sessionID":"ses_dae3060e0ffewFpGjGYcE6r2UH","item":{"type":"user","payload":{"text":"Use the bash tool to run `ls -la` in the project directory, then tell me in one sentence what files exist."},"delivery":"steer"}},"durable":{"aggregateID":"ses_dae3060e0ffewFpGjGYcE6r2UH","seq":1,"version":1}}

data: {"id":"evt_251cf9f3a001jiJ5H05MIp67rF","created":1796668890938,"type":"session.execution.started","data":{"sessionID":"ses_dae3060e0ffewFpGjGYcE6r2UH"},"durable":{"aggregateID":"ses_dae3060e0ffewFpGjGYcE6r2UH","seq":2,"version":1}}

data: {"id":"evt_251cf9f41001P37CMFU6ggwlBL","created":1796668890945,"metadata":{"instructions":{"initial":true}},"type":"session.instructions.updated","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae3060e0ffewFpGjGYcE6r2UH","delta":{}},"durable":{"aggregateID":"ses_dae3060e0ffewFpGjGYcE6r2UH","seq":3,"version":2}}

data: {"id":"evt_251cf9f43001x5CnKBRBZzWp7X","created":1796668890947,"type":"session.inbox.delivered","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae3060e0ffewFpGjGYcE6r2UH","inboxID":"msg_251cf9f37001y2mSKh1K0G6mrF"},"durable":{"aggregateID":"ses_dae3060e0ffewFpGjGYcE6r2UH","seq":4,"version":1}}

data: {"id":"evt_251cfa3d6001fg8Kx1fpHOrCy1","created":1796668892118,"type":"session.step.started","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae3060e0ffewFpGjGYcE6r2UH","agent":"build","model":{"id":"deepseek-v4.1-flash-free","providerID":"opencode","variant":"default"},"assistantMessageID":"msg_251cf9f46001C0NEzZmwFKYUHS","snapshot":"5dadd1311caf60dbb1c640bf8060a87309319eee","started":1796668890955},"durable":{"aggregateID":"ses_dae3060e0ffewFpGjGYcE6r2UH","seq":5,"version":1}}

data: {"id":"evt_251cfa3d80013IvoJAOESpBNWq","created":1796668892120,"type":"session.step.first-token","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae3060e0ffewFpGjGYcE6r2UH","assistantMessageID":"msg_251cf9f46001C0NEzZmwFKYUHS"},"durable":{"aggregateID":"ses_dae3060e0ffewFpGjGYcE6r2UH","seq":6,"version":1}}

data: {"id":"evt_251cfa3d90017M2yV5h2MdO037","created":1796668892121,"type":"session.tool.input.started","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae3060e0ffewFpGjGYcE6r2UH","assistantMessageID":"msg_251cf9f46001C0NEzZmwFKYUHS","id":"call_956e609bcd4648c98023e016","name":"shell"},"durable":{"aggregateID":"ses_dae3060e0ffewFpGjGYcE6r2UH","seq":7,"version":1}}

data: {"id":"evt_251cfa482001f6fViMf1yhSrvp","created":1796668892290,"type":"session.tool.input.ended","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae3060e0ffewFpGjGYcE6r2UH","assistantMessageID":"msg_251cf9f46001C0NEzZmwFKYUHS","id":"call_956e609bcd4648c98023e016","text":"{\"command\":\"ls -la\"}"},"durable":{"aggregateID":"ses_dae3060e0ffewFpGjGYcE6r2UH","seq":8,"version":1}}

data: {"id":"evt_251cfa484001cOL5G82HnlYQf1","created":1796668892292,"type":"session.tool.called","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae3060e0ffewFpGjGYcE6r2UH","assistantMessageID":"msg_251cf9f46001C0NEzZmwFKYUHS","id":"call_956e609bcd4648c98023e016","input":{"command":"ls -la"},"executed":false},"durable":{"aggregateID":"ses_dae3060e0ffewFpGjGYcE6r2UH","seq":9,"version":1}}

data: {"id":"evt_251cfa485001ZDfA21uzfCOPHg","created":1796668892293,"type":"session.step.streamed","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae3060e0ffewFpGjGYcE6r2UH","assistantMessageID":"msg_251cf9f46001C0NEzZmwFKYUHS"},"durable":{"aggregateID":"ses_dae3060e0ffewFpGjGYcE6r2UH","seq":10,"version":1}}

data: {"id":"evt_251cfa4c90011xkpAKUIkz35IP","created":1796668892361,"type":"shell.created","location":{"directory":"/home/dev/demo"},"data":{"info":{"id":"sh_251cfa489001tqGysc22gqFQ1f","status":"running","command":"ls -la","cwd":"/home/dev/demo","shell":"/usr/bin/bash","file":"/home/dev/oc/data/opencode/shell/d83ecffe50f33523d8b601cdf9c84aa357f16023/sh_251cfa489001tqGysc22gqFQ1f.out","metadata":{"sessionID":"ses_dae3060e0ffewFpGjGYcE6r2UH","callID":"call_956e609bcd4648c98023e016"},"time":{"started":1796668892360},"pid":368678}}}

data: {"id":"evt_251cfa4ca0019a7jbUUwSiQiEW","created":1796668892362,"type":"session.tool.progress","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae3060e0ffewFpGjGYcE6r2UH","assistantMessageID":"msg_251cf9f46001C0NEzZmwFKYUHS","id":"call_956e609bcd4648c98023e016","metadata":{"shellID":"sh_251cfa489001tqGysc22gqFQ1f"}}}

data: {"id":"evt_251cfa4cc001s1IlRnv5Hy3OGY","created":1796668892364,"type":"shell.exited","location":{"directory":"/home/dev/demo"},"data":{"id":"sh_251cfa489001tqGysc22gqFQ1f","exit":0,"status":"exited"}}

data: {"id":"evt_251cfa4cd001mcm3pPG7Nd7EdO","created":1796668892365,"type":"session.tool.success","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae3060e0ffewFpGjGYcE6r2UH","assistantMessageID":"msg_251cf9f46001C0NEzZmwFKYUHS","id":"call_956e609bcd4648c98023e016","content":[{"type":"text","text":"total 4\ndrwxr-xr-x 3 dev dev  80 Dec  7 19:40 .\ndrwxr-xr-x 3 dev dev  60 Dec  7 19:40 ..\ndrwxr-xr-x 6 dev dev 180 Dec  7 19:40 .git\n-rw-r--r-- 1 dev dev   7 Dec  7 19:40 README.md\n"}],"metadata":{"status":"completed","truncated":false,"exit":0},"executed":false},"durable":{"aggregateID":"ses_dae3060e0ffewFpGjGYcE6r2UH","seq":11,"version":2}}

data: {"id":"evt_251cfa4cf001Gp2CqO3g4ksuMM","created":1796668892367,"type":"experimental.job.updated","location":{"directory":"/home/dev/demo"},"data":{"info":{"kind":"shell","id":"sh_251cfa489001tqGysc22gqFQ1f","sessionID":"ses_dae3060e0ffewFpGjGYcE6r2UH","status":"completed","title":"ls -la","time":{"started":1796668892362,"completed":1796668892364},"shellID":"sh_251cfa489001tqGysc22gqFQ1f","command":"ls -la"}}}

data: {"id":"evt_251cfa4d3001civs6FUFOUvkB8","created":1796668892371,"type":"session.step.ended","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae3060e0ffewFpGjGYcE6r2UH","assistantMessageID":"msg_251cf9f46001C0NEzZmwFKYUHS","finish":"tool-calls","rawFinish":"tool_calls","tokens":{"input":7867,"output":40,"reasoning":0,"cache":{"read":1152,"write":0}},"cost":0,"snapshot":"5dadd1311caf60dbb1c640bf8060a87309319eee","files":[]},"durable":{"aggregateID":"ses_dae3060e0ffewFpGjGYcE6r2UH","seq":12,"version":1}}

data: {"id":"evt_251cfa4d4001ZBaZJeJdHOdBP5","created":1796668892372,"type":"session.usage.updated","data":{"sessionID":"ses_dae3060e0ffewFpGjGYcE6r2UH","cost":0,"tokens":{"input":7867,"output":40,"reasoning":0,"cache":{"read":1152,"write":0}}}}

data: {"id":"evt_251cfa8a6001XzdUgoJiAJUnkc","created":1796668893350,"type":"session.step.started","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae3060e0ffewFpGjGYcE6r2UH","agent":"build","model":{"id":"deepseek-v4.1-flash-free","providerID":"opencode","variant":"default"},"assistantMessageID":"msg_251cfa4db001uE8hT6aIYE5VRT","snapshot":"5dadd1311caf60dbb1c640bf8060a87309319eee","started":1796668892383},"durable":{"aggregateID":"ses_dae3060e0ffewFpGjGYcE6r2UH","seq":13,"version":1}}

data: {"id":"evt_251cfa8a8001MAXVJUIvN2DxXw","created":1796668893352,"type":"session.step.first-token","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae3060e0ffewFpGjGYcE6r2UH","assistantMessageID":"msg_251cfa4db001uE8hT6aIYE5VRT"},"durable":{"aggregateID":"ses_dae3060e0ffewFpGjGYcE6r2UH","seq":14,"version":1}}

data: {"id":"evt_251cfa8a9001UVBWBZVt3DeBJZ","created":1796668893353,"type":"session.text.started","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae3060e0ffewFpGjGYcE6r2UH","assistantMessageID":"msg_251cfa4db001uE8hT6aIYE5VRT","ordinal":0},"durable":{"aggregateID":"ses_dae3060e0ffewFpGjGYcE6r2UH","seq":15,"version":1}}

data: {"id":"evt_251cfa90e0010e7JKUzvv1A4sx","created":1796668893454,"type":"session.text.delta","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae3060e0ffewFpGjGYcE6r2UH","assistantMessageID":"msg_251cfa4db001uE8hT6aIYE5VRT","ordinal":0,"delta":"The project directory contains only a `README.md` file and a `.git` repository"}}

data: {"id":"evt_251cfa9470019TEUinegR8u9ji","created":1796668893511,"type":"session.text.delta","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae3060e0ffewFpGjGYcE6r2UH","assistantMessageID":"msg_251cfa4db001uE8hT6aIYE5VRT","ordinal":0,"delta":" directory."}}

data: {"id":"evt_251cfa947002weRWfzSBHDTbVu","created":1796668893511,"type":"session.text.ended","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae3060e0ffewFpGjGYcE6r2UH","assistantMessageID":"msg_251cfa4db001uE8hT6aIYE5VRT","ordinal":0,"text":"The project directory contains only a `README.md` file and a `.git` repository directory."},"durable":{"aggregateID":"ses_dae3060e0ffewFpGjGYcE6r2UH","seq":16,"version":1}}

data: {"id":"evt_251cfa949001vuZEt16qkeCcfy","created":1796668893513,"type":"session.step.streamed","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae3060e0ffewFpGjGYcE6r2UH","assistantMessageID":"msg_251cfa4db001uE8hT6aIYE5VRT"},"durable":{"aggregateID":"ses_dae3060e0ffewFpGjGYcE6r2UH","seq":17,"version":1}}

data: {"id":"evt_251cfa94e001SRvvYnz66BGk4H","created":1796668893518,"type":"session.step.ended","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae3060e0ffewFpGjGYcE6r2UH","assistantMessageID":"msg_251cfa4db001uE8hT6aIYE5VRT","finish":"stop","rawFinish":"stop","tokens":{"input":215,"output":21,"reasoning":0,"cache":{"read":8960,"write":0}},"cost":0,"snapshot":"5dadd1311caf60dbb1c640bf8060a87309319eee","files":[]},"durable":{"aggregateID":"ses_dae3060e0ffewFpGjGYcE6r2UH","seq":18,"version":1}}

data: {"id":"evt_251cfa94f001Arc5JehzetjNxN","created":1796668893520,"type":"session.usage.updated","data":{"sessionID":"ses_dae3060e0ffewFpGjGYcE6r2UH","cost":0,"tokens":{"input":8082,"output":61,"reasoning":0,"cache":{"read":10112,"write":0}}}}

data: {"id":"evt_251cfa952001GUvD99iXDz0yPl","created":1796668893522,"type":"session.execution.succeeded","data":{"sessionID":"ses_dae3060e0ffewFpGjGYcE6r2UH"},"durable":{"aggregateID":"ses_dae3060e0ffewFpGjGYcE6r2UH","seq":19,"version":1}}

: heartbeat

data: {"id":"evt_251d067ca001TH38gcc6b9fLFF","created":1796668942282,"type":"session.created","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae2f9836ffeIpRhQBIgBvcQd2","slug":"gentle-eagle","version":"2.4.5","projectID":"d83ecffe50f33523d8b601cdf9c84aa357f16023","location":{"directory":"/home/dev/demo"},"subpath":"","title":"Perm run 2","agent":"build","permissions":[{"action":"shell","resource":"*","effect":"ask"}],"model":{"id":"deepseek-v4.1-flash-free","providerID":"opencode"}},"durable":{"aggregateID":"ses_dae2f9836ffeIpRhQBIgBvcQd2","seq":0,"version":1}}

data: {"id":"evt_251d067da002GofYo4LeeIBEek","created":1796668942298,"type":"session.inbox.enqueued","location":{"directory":"/home/dev/demo"},"data":{"inboxID":"msg_251d067da001XvTOdDvh2MKOqH","sessionID":"ses_dae2f9836ffeIpRhQBIgBvcQd2","item":{"type":"user","payload":{"text":"Use the shell tool to run `git status` in the project directory, then summarise in one sentence."},"delivery":"steer"}},"durable":{"aggregateID":"ses_dae2f9836ffeIpRhQBIgBvcQd2","seq":1,"version":1}}

data: {"id":"evt_251d067dc001OxpZVptoqwpmzn","created":1796668942300,"type":"session.execution.started","data":{"sessionID":"ses_dae2f9836ffeIpRhQBIgBvcQd2"},"durable":{"aggregateID":"ses_dae2f9836ffeIpRhQBIgBvcQd2","seq":2,"version":1}}

data: {"id":"evt_251d067e1001uu8SFtvnoTSiub","created":1796668942305,"metadata":{"instructions":{"initial":true}},"type":"session.instructions.updated","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae2f9836ffeIpRhQBIgBvcQd2","delta":{}},"durable":{"aggregateID":"ses_dae2f9836ffeIpRhQBIgBvcQd2","seq":3,"version":2}}

data: {"id":"evt_251d067e2001dkVYIp7CDy7Q3N","created":1796668942307,"type":"session.inbox.delivered","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae2f9836ffeIpRhQBIgBvcQd2","inboxID":"msg_251d067da001XvTOdDvh2MKOqH"},"durable":{"aggregateID":"ses_dae2f9836ffeIpRhQBIgBvcQd2","seq":4,"version":1}}

data: {"id":"evt_251d0709a001es1Q1SMdFqyLZk","created":1796668944538,"type":"session.step.started","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae2f9836ffeIpRhQBIgBvcQd2","agent":"build","model":{"id":"deepseek-v4.1-flash-free","providerID":"opencode","variant":"default"},"assistantMessageID":"msg_251d067e7001UrKQwGnhgnCLVF","snapshot":"5dadd1311caf60dbb1c640bf8060a87309319eee","started":1796668942317},"durable":{"aggregateID":"ses_dae2f9836ffeIpRhQBIgBvcQd2","seq":5,"version":1}}

data: {"id":"evt_251d0709c001Ubv3eao45VFg16","created":1796668944540,"type":"session.step.first-token","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae2f9836ffeIpRhQBIgBvcQd2","assistantMessageID":"msg_251d067e7001UrKQwGnhgnCLVF"},"durable":{"aggregateID":"ses_dae2f9836ffeIpRhQBIgBvcQd2","seq":6,"version":1}}

data: {"id":"evt_251d0709d001h7Z7ME6yN7b2kY","created":1796668944541,"type":"session.tool.input.started","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae2f9836ffeIpRhQBIgBvcQd2","assistantMessageID":"msg_251d067e7001UrKQwGnhgnCLVF","id":"call_dad47cc7a74d4284acfb5ee7","name":"shell"},"durable":{"aggregateID":"ses_dae2f9836ffeIpRhQBIgBvcQd2","seq":7,"version":1}}

data: {"id":"evt_251d07146001FSTAw7yHCZcrQM","created":1796668944710,"type":"session.tool.input.ended","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae2f9836ffeIpRhQBIgBvcQd2","assistantMessageID":"msg_251d067e7001UrKQwGnhgnCLVF","id":"call_dad47cc7a74d4284acfb5ee7","text":"{\"command\":\"git status\"}"},"durable":{"aggregateID":"ses_dae2f9836ffeIpRhQBIgBvcQd2","seq":8,"version":1}}

data: {"id":"evt_251d071480013h7s9hveCiJjN3","created":1796668944712,"type":"session.tool.called","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae2f9836ffeIpRhQBIgBvcQd2","assistantMessageID":"msg_251d067e7001UrKQwGnhgnCLVF","id":"call_dad47cc7a74d4284acfb5ee7","input":{"command":"git status"},"executed":false},"durable":{"aggregateID":"ses_dae2f9836ffeIpRhQBIgBvcQd2","seq":9,"version":1}}

data: {"id":"evt_251d07149001IK93OvsSWuNoSc","created":1796668944713,"type":"session.step.streamed","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae2f9836ffeIpRhQBIgBvcQd2","assistantMessageID":"msg_251d067e7001UrKQwGnhgnCLVF"},"durable":{"aggregateID":"ses_dae2f9836ffeIpRhQBIgBvcQd2","seq":10,"version":1}}

data: {"id":"evt_251d0714b001p6o0OF38RvpJQn","created":1796668944715,"type":"project.updated","location":{"directory":"/home/dev/demo"},"data":{"id":"d83ecffe50f33523d8b601cdf9c84aa357f16023","canonical":"/home/dev/demo","vcs":"git","time":{"created":1796668822352,"updated":1796668822352,"active":1796668944712},"sandboxes":[]}}

data: {"id":"evt_251d0714c002oW22FDx55qyST3","created":1796668944716,"type":"permission.asked","location":{"directory":"/home/dev/demo"},"data":{"id":"per_251d0714c00123HFZ3Z0DhkNf0","sessionID":"ses_dae2f9836ffeIpRhQBIgBvcQd2","action":"shell","resources":["git status"],"save":["git status *"],"source":{"type":"tool","messageID":"msg_251d067e7001UrKQwGnhgnCLVF","id":"call_dad47cc7a74d4284acfb5ee7"}}}

data: {"id":"evt_251d08f33001IiMaGBbGJn7Zsw","created":1796668952371,"type":"permission.replied","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae2f9836ffeIpRhQBIgBvcQd2","requestID":"per_251d0714c00123HFZ3Z0DhkNf0","reply":"once"}}

data: {"id":"evt_251d08f3f0011lCVFZSJPFji04","created":1796668952383,"type":"shell.created","location":{"directory":"/home/dev/demo"},"data":{"info":{"id":"sh_251d08f34001Bb90unqchBp5Cv","status":"running","command":"git status","cwd":"/home/dev/demo","shell":"/usr/bin/bash","file":"/home/dev/oc/data/opencode/shell/d83ecffe50f33523d8b601cdf9c84aa357f16023/sh_251d08f34001Bb90unqchBp5Cv.out","metadata":{"sessionID":"ses_dae2f9836ffeIpRhQBIgBvcQd2","callID":"call_dad47cc7a74d4284acfb5ee7"},"time":{"started":1796668952374},"pid":374914}}}

data: {"id":"evt_251d08f3f002NPqlXHyNMoCWMt","created":1796668952383,"type":"session.tool.progress","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae2f9836ffeIpRhQBIgBvcQd2","assistantMessageID":"msg_251d067e7001UrKQwGnhgnCLVF","id":"call_dad47cc7a74d4284acfb5ee7","metadata":{"shellID":"sh_251d08f34001Bb90unqchBp5Cv"}}}

data: {"id":"evt_251d08f42001PN69q3sen27yO1","created":1796668952386,"type":"shell.exited","location":{"directory":"/home/dev/demo"},"data":{"id":"sh_251d08f34001Bb90unqchBp5Cv","exit":0,"status":"exited"}}

data: {"id":"evt_251d08f43001mtp5jX5w1rPQDe","created":1796668952387,"type":"session.tool.success","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae2f9836ffeIpRhQBIgBvcQd2","assistantMessageID":"msg_251d067e7001UrKQwGnhgnCLVF","id":"call_dad47cc7a74d4284acfb5ee7","content":[{"type":"text","text":"On branch master\n\nNo commits yet\n\nUntracked files:\n  (use \"git add <file>...\" to include in what will be committed)\n\tREADME.md\n\nnothing added to commit but untracked files present (use \"git add\" to track)\n"}],"metadata":{"status":"completed","truncated":false,"exit":0},"executed":false},"durable":{"aggregateID":"ses_dae2f9836ffeIpRhQBIgBvcQd2","seq":11,"version":2}}

data: {"id":"evt_251d08f45001krI0ne16Kmbcg0","created":1796668952389,"type":"experimental.job.updated","location":{"directory":"/home/dev/demo"},"data":{"info":{"kind":"shell","id":"sh_251d08f34001Bb90unqchBp5Cv","sessionID":"ses_dae2f9836ffeIpRhQBIgBvcQd2","status":"completed","title":"git status","time":{"started":1796668952383,"completed":1796668952386},"shellID":"sh_251d08f34001Bb90unqchBp5Cv","command":"git status"}}}

data: {"id":"evt_251d08f4c001AfOewoRYjUnwEb","created":1796668952396,"type":"session.step.ended","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae2f9836ffeIpRhQBIgBvcQd2","assistantMessageID":"msg_251d067e7001UrKQwGnhgnCLVF","finish":"tool-calls","rawFinish":"tool_calls","tokens":{"input":7863,"output":39,"reasoning":0,"cache":{"read":1152,"write":0}},"cost":0,"snapshot":"5dadd1311caf60dbb1c640bf8060a87309319eee","files":[]},"durable":{"aggregateID":"ses_dae2f9836ffeIpRhQBIgBvcQd2","seq":12,"version":1}}

data: {"id":"evt_251d08f4e0016td23IyPr35r7U","created":1796668952398,"type":"session.usage.updated","data":{"sessionID":"ses_dae2f9836ffeIpRhQBIgBvcQd2","cost":0,"tokens":{"input":7863,"output":39,"reasoning":0,"cache":{"read":1152,"write":0}}}}

data: {"id":"evt_251d09476001gHaTWSvzOaY5rE","created":1796668953718,"type":"session.step.started","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae2f9836ffeIpRhQBIgBvcQd2","agent":"build","model":{"id":"deepseek-v4.1-flash-free","providerID":"opencode","variant":"default"},"assistantMessageID":"msg_251d08f550014cN5Dt9nAqbiwy","snapshot":"5dadd1311caf60dbb1c640bf8060a87309319eee","started":1796668952409},"durable":{"aggregateID":"ses_dae2f9836ffeIpRhQBIgBvcQd2","seq":13,"version":1}}

data: {"id":"evt_251d09479001czTgOAIz8UCEjR","created":1796668953721,"type":"session.step.first-token","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae2f9836ffeIpRhQBIgBvcQd2","assistantMessageID":"msg_251d08f550014cN5Dt9nAqbiwy"},"durable":{"aggregateID":"ses_dae2f9836ffeIpRhQBIgBvcQd2","seq":14,"version":1}}

data: {"id":"evt_251d0947a001hMFQ9VYy0qXHMs","created":1796668953722,"type":"session.text.started","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae2f9836ffeIpRhQBIgBvcQd2","assistantMessageID":"msg_251d08f550014cN5Dt9nAqbiwy","ordinal":0},"durable":{"aggregateID":"ses_dae2f9836ffeIpRhQBIgBvcQd2","seq":15,"version":1}}

data: {"id":"evt_251d094e0001TvXcZXpKwQqblB","created":1796668953824,"type":"session.text.delta","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae2f9836ffeIpRhQBIgBvcQd2","assistantMessageID":"msg_251d08f550014cN5Dt9nAqbiwy","ordinal":0,"delta":"The repo is on branch `master` with no commits yet, and `README.md` is the only file"}}

data: {"id":"evt_251d09562001mEJPi53Mj67tq9","created":1796668953954,"type":"session.text.delta","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae2f9836ffeIpRhQBIgBvcQd2","assistantMessageID":"msg_251d08f550014cN5Dt9nAqbiwy","ordinal":0,"delta":" present, currently"}}

data: {"id":"evt_251d095ce00138IKVRKoOFAwwx","created":1796668954062,"type":"session.text.delta","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae2f9836ffeIpRhQBIgBvcQd2","assistantMessageID":"msg_251d08f550014cN5Dt9nAqbiwy","ordinal":0,"delta":" untracked."}}

data: {"id":"evt_251d095ce0021bjPZmVivgZyoF","created":1796668954062,"type":"session.text.ended","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae2f9836ffeIpRhQBIgBvcQd2","assistantMessageID":"msg_251d08f550014cN5Dt9nAqbiwy","ordinal":0,"text":"The repo is on branch `master` with no commits yet, and `README.md` is the only file present, currently untracked."},"durable":{"aggregateID":"ses_dae2f9836ffeIpRhQBIgBvcQd2","seq":16,"version":1}}

data: {"id":"evt_251d095cf001MnswSOMN5zYzHa","created":1796668954063,"type":"session.step.streamed","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae2f9836ffeIpRhQBIgBvcQd2","assistantMessageID":"msg_251d08f550014cN5Dt9nAqbiwy"},"durable":{"aggregateID":"ses_dae2f9836ffeIpRhQBIgBvcQd2","seq":17,"version":1}}

data: {"id":"evt_251d095d4001MMRPhQXc2ip4ss","created":1796668954068,"type":"session.step.ended","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae2f9836ffeIpRhQBIgBvcQd2","assistantMessageID":"msg_251d08f550014cN5Dt9nAqbiwy","finish":"stop","rawFinish":"stop","tokens":{"input":159,"output":31,"reasoning":0,"cache":{"read":8960,"write":0}},"cost":0,"snapshot":"5dadd1311caf60dbb1c640bf8060a87309319eee","files":[]},"durable":{"aggregateID":"ses_dae2f9836ffeIpRhQBIgBvcQd2","seq":18,"version":1}}

data: {"id":"evt_251d095d5001Kfny51aKZzuMZ0","created":1796668954069,"type":"session.usage.updated","data":{"sessionID":"ses_dae2f9836ffeIpRhQBIgBvcQd2","cost":0,"tokens":{"input":8022,"output":70,"reasoning":0,"cache":{"read":10112,"write":0}}}}

data: {"id":"evt_251d095d7001txMzPowdNIyrsw","created":1796668954071,"type":"session.execution.succeeded","data":{"sessionID":"ses_dae2f9836ffeIpRhQBIgBvcQd2"},"durable":{"aggregateID":"ses_dae2f9836ffeIpRhQBIgBvcQd2","seq":19,"version":1}}

data: {"id":"evt_251d0b2790012D9oG7guiLwRze","created":1796668961401,"type":"session.created","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae2f4d91fferqpoOclkyXni4w","slug":"shiny-comet","version":"2.4.5","projectID":"d83ecffe50f33523d8b601cdf9c84aa357f16023","location":{"directory":"/home/dev/demo"},"subpath":"","title":"Question run","agent":"build","model":{"id":"deepseek-v4.1-flash-free","providerID":"opencode"}},"durable":{"aggregateID":"ses_dae2f4d91fferqpoOclkyXni4w","seq":0,"version":1}}

data: {"id":"evt_251d0b2860015e6FzWPIe5nDSR","created":1796668961414,"type":"session.inbox.enqueued","location":{"directory":"/home/dev/demo"},"data":{"inboxID":"msg_251d0b285001bHAjlwtfDIGf5z","sessionID":"ses_dae2f4d91fferqpoOclkyXni4w","item":{"type":"user","payload":{"text":"Use your question tool to ask me which test runner to use, offering exactly two options: vitest and jest. After I answer, reply with one sentence confirming my choice."},"delivery":"steer"}},"durable":{"aggregateID":"ses_dae2f4d91fferqpoOclkyXni4w","seq":1,"version":1}}

data: {"id":"evt_251d0b2870018oT8z7DxWrS8gp","created":1796668961415,"type":"session.execution.started","data":{"sessionID":"ses_dae2f4d91fferqpoOclkyXni4w"},"durable":{"aggregateID":"ses_dae2f4d91fferqpoOclkyXni4w","seq":2,"version":1}}

data: {"id":"evt_251d0b28d001qUyDwp96VtPLpe","created":1796668961421,"metadata":{"instructions":{"initial":true}},"type":"session.instructions.updated","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae2f4d91fferqpoOclkyXni4w","delta":{}},"durable":{"aggregateID":"ses_dae2f4d91fferqpoOclkyXni4w","seq":3,"version":2}}

data: {"id":"evt_251d0b28e001s4L3mrgKO4tihk","created":1796668961422,"type":"session.inbox.delivered","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae2f4d91fferqpoOclkyXni4w","inboxID":"msg_251d0b285001bHAjlwtfDIGf5z"},"durable":{"aggregateID":"ses_dae2f4d91fferqpoOclkyXni4w","seq":4,"version":1}}

data: {"id":"evt_251d0bad5001GKPdidEIpXiRHU","created":1796668963541,"type":"session.step.started","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae2f4d91fferqpoOclkyXni4w","agent":"build","model":{"id":"deepseek-v4.1-flash-free","providerID":"opencode","variant":"default"},"assistantMessageID":"msg_251d0b292001iI1otrbMKclg3h","snapshot":"5dadd1311caf60dbb1c640bf8060a87309319eee","started":1796668961430},"durable":{"aggregateID":"ses_dae2f4d91fferqpoOclkyXni4w","seq":5,"version":1}}

data: {"id":"evt_251d0bad6001QlTjuBLbCk5Q2Z","created":1796668963542,"type":"session.step.first-token","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae2f4d91fferqpoOclkyXni4w","assistantMessageID":"msg_251d0b292001iI1otrbMKclg3h"},"durable":{"aggregateID":"ses_dae2f4d91fferqpoOclkyXni4w","seq":6,"version":1}}

data: {"id":"evt_251d0bad70016G6CR6hPIYkHNx","created":1796668963543,"type":"session.text.started","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae2f4d91fferqpoOclkyXni4w","assistantMessageID":"msg_251d0b292001iI1otrbMKclg3h","ordinal":0},"durable":{"aggregateID":"ses_dae2f4d91fferqpoOclkyXni4w","seq":7,"version":1}}

data: {"id":"evt_251d0bb29001KLNc6Ti5aYX7Dr","created":1796668963625,"type":"session.text.delta","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae2f4d91fferqpoOclkyXni4w","assistantMessageID":"msg_251d0b292001iI1otrbMKclg3h","ordinal":0,"delta":"I'll ask you about the test runner now."}}

data: {"id":"evt_251d0bb29002xxGi2UQLmiTeW2","created":1796668963625,"type":"session.tool.input.started","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae2f4d91fferqpoOclkyXni4w","assistantMessageID":"msg_251d0b292001iI1otrbMKclg3h","id":"call_eec282326f254a2fb3da43d8","name":"question"},"durable":{"aggregateID":"ses_dae2f4d91fferqpoOclkyXni4w","seq":8,"version":1}}

data: {"id":"evt_251d0be16001kvdcuAsR1knDsU","created":1796668964374,"type":"session.tool.input.ended","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae2f4d91fferqpoOclkyXni4w","assistantMessageID":"msg_251d0b292001iI1otrbMKclg3h","id":"call_eec282326f254a2fb3da43d8","text":"{\"questions\":[{\"question\":\"Which test runner should I use for this project?\",\"header\":\"Test runner\",\"options\":[{\"label\":\"vitest\",\"description\":\"Fast Vite-native test runner with ESM support out of the box.\"},{\"label\":\"jest\",\"description\":\"W…"},"durable":{"aggregateID":"ses_dae2f4d91fferqpoOclkyXni4w","seq":9,"version":1}}

data: {"id":"evt_251d0be17001j8cLtsOvaiPlRj","created":1796668964375,"type":"session.tool.called","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae2f4d91fferqpoOclkyXni4w","assistantMessageID":"msg_251d0b292001iI1otrbMKclg3h","id":"call_eec282326f254a2fb3da43d8","input":{"questions":[{"question":"Which test runner should I use for this project?","header":"Test runner","options":[{"label":"vitest","description":"Fast Vite-native test runner with ESM support out of the box."},{"label":"jest","description":"Widely-used test runner with a large ecosystem and broad tooling support."}]}]},"executed":false},"durable":{"aggregateID":"ses_dae2f4d91fferqpoOclkyXni4w","seq":10,"version":1}}

data: {"id":"evt_251d0be19001gEkYv1n4nmh03H","created":1796668964377,"type":"session.text.ended","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae2f4d91fferqpoOclkyXni4w","assistantMessageID":"msg_251d0b292001iI1otrbMKclg3h","ordinal":0,"text":"I'll ask you about the test runner now."},"durable":{"aggregateID":"ses_dae2f4d91fferqpoOclkyXni4w","seq":11,"version":1}}

data: {"id":"evt_251d0be1a001GerGcrW3Z10pvy","created":1796668964378,"type":"session.step.streamed","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae2f4d91fferqpoOclkyXni4w","assistantMessageID":"msg_251d0b292001iI1otrbMKclg3h"},"durable":{"aggregateID":"ses_dae2f4d91fferqpoOclkyXni4w","seq":12,"version":1}}

data: {"id":"evt_251d0be1d002lmPhNCW5UjEs4Q","created":1796668964381,"type":"form.created","location":{"directory":"/home/dev/demo"},"data":{"form":{"id":"frm_251d0be1d001JJf7C3vfiiMc7V","sessionID":"ses_dae2f4d91fferqpoOclkyXni4w","title":"Questions","metadata":{"kind":"question","tool":{"messageID":"msg_251d0b292001iI1otrbMKclg3h","id":"call_eec282326f254a2fb3da43d8"}},"fields":[{"key":"q0","title":"Test runner","description":"Which test runner should I use for this project?","type":"string","options":[{"value":"vitest","label":"vitest","description":"Fast Vite-native test runner with ESM support out of the box."},{"value":"jest","label":"jest","description":"Widely-used test runner with a large ecosystem and broad tooling support."}],"custom":true}]}}}

data: {"id":"evt_251d0d45b001B9Wp2VqPRDuS55","created":1796668970075,"type":"form.replied","location":{"directory":"/home/dev/demo"},"data":{"id":"frm_251d0be1d001JJf7C3vfiiMc7V","sessionID":"ses_dae2f4d91fferqpoOclkyXni4w","answer":{"q0":"vitest"}}}

data: {"id":"evt_251d0d45b0022DP2goKvAnjgLU","created":1796668970075,"type":"session.tool.success","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae2f4d91fferqpoOclkyXni4w","assistantMessageID":"msg_251d0b292001iI1otrbMKclg3h","id":"call_eec282326f254a2fb3da43d8","content":[{"type":"text","text":"User has answered your questions: \"Which test runner should I use for this project?\"=\"vitest\". You can now continue with the user's answers in mind."}],"metadata":{"answers":[["vitest"]],"truncated":false},"executed":false},"durable":{"aggregateID":"ses_dae2f4d91fferqpoOclkyXni4w","seq":13,"version":2}}

data: {"id":"evt_251d0d461001RbG5NdEjyrP2Qj","created":1796668970081,"type":"session.step.ended","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae2f4d91fferqpoOclkyXni4w","assistantMessageID":"msg_251d0b292001iI1otrbMKclg3h","finish":"tool-calls","rawFinish":"tool_calls","tokens":{"input":7876,"output":127,"reasoning":0,"cache":{"read":1152,"write":0}},"cost":0,"snapshot":"5dadd1311caf60dbb1c640bf8060a87309319eee","files":[]},"durable":{"aggregateID":"ses_dae2f4d91fferqpoOclkyXni4w","seq":14,"version":1}}

data: {"id":"evt_251d0d462001CT3m1FC6AudIOD","created":1796668970082,"type":"session.usage.updated","data":{"sessionID":"ses_dae2f4d91fferqpoOclkyXni4w","cost":0,"tokens":{"input":7876,"output":127,"reasoning":0,"cache":{"read":1152,"write":0}}}}

data: {"id":"evt_251d0d8ac001wnTNH6Gj9Dt1Au","created":1796668971180,"type":"session.step.started","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae2f4d91fferqpoOclkyXni4w","agent":"build","model":{"id":"deepseek-v4.1-flash-free","providerID":"opencode","variant":"default"},"assistantMessageID":"msg_251d0d46a001EF6wUh713924HR","snapshot":"5dadd1311caf60dbb1c640bf8060a87309319eee","started":1796668970094},"durable":{"aggregateID":"ses_dae2f4d91fferqpoOclkyXni4w","seq":15,"version":1}}

data: {"id":"evt_251d0d8ae001SWZ7QxayF5TbBY","created":1796668971182,"type":"session.step.first-token","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae2f4d91fferqpoOclkyXni4w","assistantMessageID":"msg_251d0d46a001EF6wUh713924HR"},"durable":{"aggregateID":"ses_dae2f4d91fferqpoOclkyXni4w","seq":16,"version":1}}

data: {"id":"evt_251d0d8af001L4UsS1sfP2qtvQ","created":1796668971183,"type":"session.text.started","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae2f4d91fferqpoOclkyXni4w","assistantMessageID":"msg_251d0d46a001EF6wUh713924HR","ordinal":0},"durable":{"aggregateID":"ses_dae2f4d91fferqpoOclkyXni4w","seq":17,"version":1}}

data: {"id":"evt_251d0d914001JZB1se7VezdnDf","created":1796668971284,"type":"session.text.delta","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae2f4d91fferqpoOclkyXni4w","assistantMessageID":"msg_251d0d46a001EF6wUh713924HR","ordinal":0,"delta":"You chose vitest, so I'll use"}}

data: {"id":"evt_251d0d9a000157S07AiMhoauTf","created":1796668971424,"type":"session.text.delta","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae2f4d91fferqpoOclkyXni4w","assistantMessageID":"msg_251d0d46a001EF6wUh713924HR","ordinal":0,"delta":" it as the test runner for this project."}}

data: {"id":"evt_251d0d9b2001WNsQxVeMECfwRR","created":1796668971442,"type":"session.text.ended","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae2f4d91fferqpoOclkyXni4w","assistantMessageID":"msg_251d0d46a001EF6wUh713924HR","ordinal":0,"text":"You chose vitest, so I'll use it as the test runner for this project."},"durable":{"aggregateID":"ses_dae2f4d91fferqpoOclkyXni4w","seq":18,"version":1}}

data: {"id":"evt_251d0d9b3001Q5lJM8LswCVza1","created":1796668971443,"type":"session.step.streamed","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae2f4d91fferqpoOclkyXni4w","assistantMessageID":"msg_251d0d46a001EF6wUh713924HR"},"durable":{"aggregateID":"ses_dae2f4d91fferqpoOclkyXni4w","seq":19,"version":1}}

data: {"id":"evt_251d0d9b8001HX38mti1iv2Pb7","created":1796668971448,"type":"session.step.ended","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae2f4d91fferqpoOclkyXni4w","assistantMessageID":"msg_251d0d46a001EF6wUh713924HR","finish":"stop","rawFinish":"stop","tokens":{"input":238,"output":20,"reasoning":0,"cache":{"read":8960,"write":0}},"cost":0,"snapshot":"5dadd1311caf60dbb1c640bf8060a87309319eee","files":[]},"durable":{"aggregateID":"ses_dae2f4d91fferqpoOclkyXni4w","seq":20,"version":1}}

data: {"id":"evt_251d0d9ba001ZQ1JNI4Owr2MZP","created":1796668971450,"type":"session.usage.updated","data":{"sessionID":"ses_dae2f4d91fferqpoOclkyXni4w","cost":0,"tokens":{"input":8114,"output":147,"reasoning":0,"cache":{"read":10112,"write":0}}}}

data: {"id":"evt_251d0d9bc001VqhaenoIB7ViG9","created":1796668971452,"type":"session.execution.succeeded","data":{"sessionID":"ses_dae2f4d91fferqpoOclkyXni4w"},"durable":{"aggregateID":"ses_dae2f4d91fferqpoOclkyXni4w","seq":21,"version":1}}

data: {"id":"evt_251d10210001156g4D8xPQ1grP","created":1796668981776,"type":"session.created","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae2efdf1ffeZKJTrcaYOEjU2R","slug":"calm-lagoon","version":"2.4.5","projectID":"d83ecffe50f33523d8b601cdf9c84aa357f16023","location":{"directory":"/home/dev/demo"},"subpath":"","title":"Interrupt run","agent":"build","model":{"id":"deepseek-v4.1-flash-free","providerID":"opencode"}},"durable":{"aggregateID":"ses_dae2efdf1ffeZKJTrcaYOEjU2R","seq":0,"version":1}}

data: {"id":"evt_251d10220001RuoXHBmuvfbJAa","created":1796668981792,"type":"session.inbox.enqueued","location":{"directory":"/home/dev/demo"},"data":{"inboxID":"msg_251d1021f001Q7enlYsyXAbFpv","sessionID":"ses_dae2efdf1ffeZKJTrcaYOEjU2R","item":{"type":"user","payload":{"text":"Use the shell tool to run `sleep 40 && echo done`. Then say finished."},"delivery":"steer"}},"durable":{"aggregateID":"ses_dae2efdf1ffeZKJTrcaYOEjU2R","seq":1,"version":1}}

data: {"id":"evt_251d10222001Oous78z9qhsxam","created":1796668981794,"type":"session.execution.started","data":{"sessionID":"ses_dae2efdf1ffeZKJTrcaYOEjU2R"},"durable":{"aggregateID":"ses_dae2efdf1ffeZKJTrcaYOEjU2R","seq":2,"version":1}}

data: {"id":"evt_251d10228001TPCtA3z0uBQLzP","created":1796668981800,"metadata":{"instructions":{"initial":true}},"type":"session.instructions.updated","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae2efdf1ffeZKJTrcaYOEjU2R","delta":{}},"durable":{"aggregateID":"ses_dae2efdf1ffeZKJTrcaYOEjU2R","seq":3,"version":2}}

data: {"id":"evt_251d10229001G65wDiyAMXIuaC","created":1796668981801,"type":"session.inbox.delivered","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae2efdf1ffeZKJTrcaYOEjU2R","inboxID":"msg_251d1021f001Q7enlYsyXAbFpv"},"durable":{"aggregateID":"ses_dae2efdf1ffeZKJTrcaYOEjU2R","seq":4,"version":1}}

data: {"id":"evt_251d104fc001837nAzWrJ7MePp","created":1796668982524,"type":"session.step.started","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae2efdf1ffeZKJTrcaYOEjU2R","agent":"build","model":{"id":"deepseek-v4.1-flash-free","providerID":"opencode","variant":"default"},"assistantMessageID":"msg_251d1022d001XECSES1fTMir0C","snapshot":"5dadd1311caf60dbb1c640bf8060a87309319eee","started":1796668981810},"durable":{"aggregateID":"ses_dae2efdf1ffeZKJTrcaYOEjU2R","seq":5,"version":1}}

data: {"id":"evt_251d104fe001HjNbL8Pm8HHPaF","created":1796668982526,"type":"session.step.first-token","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae2efdf1ffeZKJTrcaYOEjU2R","assistantMessageID":"msg_251d1022d001XECSES1fTMir0C"},"durable":{"aggregateID":"ses_dae2efdf1ffeZKJTrcaYOEjU2R","seq":6,"version":1}}

data: {"id":"evt_251d10500001pHEMiCGhuhZT6B","created":1796668982528,"type":"session.reasoning.started","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae2efdf1ffeZKJTrcaYOEjU2R","assistantMessageID":"msg_251d1022d001XECSES1fTMir0C","ordinal":0,"native":{"reasoningField":"reasoning_content"}},"durable":{"aggregateID":"ses_dae2efdf1ffeZKJTrcaYOEjU2R","seq":7,"version":1}}

data: {"id":"evt_251d10565001o2rm3z8TSBGVO6","created":1796668982629,"type":"session.reasoning.delta","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae2efdf1ffeZKJTrcaYOEjU2R","assistantMessageID":"msg_251d1022d001XECSES1fTMir0C","ordinal":0,"delta":"The"}}

data: {"id":"evt_251d10609001DffsvGF9ZfFMBr","created":1796668982793,"type":"session.reasoning.delta","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae2efdf1ffeZKJTrcaYOEjU2R","assistantMessageID":"msg_251d1022d001XECSES1fTMir0C","ordinal":0,"delta":" user wants me to run a shell command that sleeps 40 seconds. The default timeout is 120000ms so it will finish. Let me just run it"}}

data: {"id":"evt_251d1069e001Y9UbnBfxvTnPvb","created":1796668982942,"type":"session.reasoning.delta","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae2efdf1ffeZKJTrcaYOEjU2R","assistantMessageID":"msg_251d1022d001XECSES1fTMir0C","ordinal":0,"delta":".\n\nActually, the shell tool timeout default is 120000ms (120s), so 40s is fine."}}

data: {"id":"evt_251d1073d001BRRTpyTBHOzCB4","created":1796668983101,"type":"session.reasoning.delta","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae2efdf1ffeZKJTrcaYOEjU2R","assistantMessageID":"msg_251d1022d001XECSES1fTMir0C","ordinal":0,"delta":"\n\nBut wait — there's a rule about"}}

data: {"id":"evt_251d107ab001jRcy5Iux0gQZ4C","created":1796668983211,"type":"session.reasoning.delta","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae2efdf1ffeZKJTrcaYOEjU2R","assistantMessageID":"msg_251d1022d001XECSES1fTMir0C","ordinal":0,"delta":" not sleeping/polling. That applies"}}

data: {"id":"evt_251d1084d001eue41NfnTSyQ8M","created":1796668983373,"type":"session.reasoning.delta","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae2efdf1ffeZKJTrcaYOEjU2R","assistantMessageID":"msg_251d1022d001XECSES1fTMir0C","ordinal":0,"delta":" to background subagents. Here the user explicitly asked to run sleep"}}

data: {"id":"evt_251d10927001UvTO4J3DE27qNC","created":1796668983591,"type":"session.reasoning.delta","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae2efdf1ffeZKJTrcaYOEjU2R","assistantMessageID":"msg_251d1022d001XECSES1fTMir0C","ordinal":0,"delta":". Fine.\n\nLet me run it."}}

data: {"id":"evt_251d10a47001ZUeCL20672mnHb","created":1796668983879,"type":"session.tool.input.started","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae2efdf1ffeZKJTrcaYOEjU2R","assistantMessageID":"msg_251d1022d001XECSES1fTMir0C","id":"call-c767f7b4-b6fe-4300-988a-60379934b710","name":"shell"},"durable":{"aggregateID":"ses_dae2efdf1ffeZKJTrcaYOEjU2R","seq":8,"version":1}}

data: {"id":"evt_251d10a49001zsk1PzxUY0n8MQ","created":1796668983881,"type":"session.reasoning.ended","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae2efdf1ffeZKJTrcaYOEjU2R","assistantMessageID":"msg_251d1022d001XECSES1fTMir0C","ordinal":0,"text":"The user wants me to run a shell command that sleeps 40 seconds. The default timeout is 120000ms so it will finish. Let me just run it.\n\nActually, the shell tool timeout default is 120000ms (120s), so 40s is fine.\n\nBut wait — there's a rule…","native":{"reasoningField":"reasoning_content"}},"durable":{"aggregateID":"ses_dae2efdf1ffeZKJTrcaYOEjU2R","seq":9,"version":1}}

data: {"id":"evt_251d10a4a001a6PKarghZf5K69","created":1796668983882,"type":"session.tool.input.ended","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae2efdf1ffeZKJTrcaYOEjU2R","assistantMessageID":"msg_251d1022d001XECSES1fTMir0C","id":"call-c767f7b4-b6fe-4300-988a-60379934b710","text":"{\"command\": \"sleep 40 && echo done\"}"},"durable":{"aggregateID":"ses_dae2efdf1ffeZKJTrcaYOEjU2R","seq":10,"version":1}}

data: {"id":"evt_251d10a4b001NcR8JD1pLDydge","created":1796668983883,"type":"session.tool.called","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae2efdf1ffeZKJTrcaYOEjU2R","assistantMessageID":"msg_251d1022d001XECSES1fTMir0C","id":"call-c767f7b4-b6fe-4300-988a-60379934b710","input":{"command":"sleep 40 && echo done"},"executed":false},"durable":{"aggregateID":"ses_dae2efdf1ffeZKJTrcaYOEjU2R","seq":11,"version":1}}

data: {"id":"evt_251d10a4c001wFBhBY6ZjUwoV2","created":1796668983884,"type":"session.step.streamed","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae2efdf1ffeZKJTrcaYOEjU2R","assistantMessageID":"msg_251d1022d001XECSES1fTMir0C"},"durable":{"aggregateID":"ses_dae2efdf1ffeZKJTrcaYOEjU2R","seq":12,"version":1}}

data: {"id":"evt_251d10a50001ozLvmVpQt72zL0","created":1796668983888,"type":"shell.created","location":{"directory":"/home/dev/demo"},"data":{"info":{"id":"sh_251d10a4e00167EYIRPvd6pP3l","status":"running","command":"sleep 40 && echo done","cwd":"/home/dev/demo","shell":"/usr/bin/bash","file":"/home/dev/oc/data/opencode/shell/d83ecffe50f33523d8b601cdf9c84aa357f16023/sh_251d10a4e00167EYIRPvd6pP3l.out","metadata":{"sessionID":"ses_dae2efdf1ffeZKJTrcaYOEjU2R","callID":"call-c767f7b4-b6fe-4300-988a-60379934b710"},"time":{"started":1796668983887},"pid":377782}}}

data: {"id":"evt_251d10a510019bfJ4MA1tk9soN","created":1796668983889,"type":"session.tool.progress","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae2efdf1ffeZKJTrcaYOEjU2R","assistantMessageID":"msg_251d1022d001XECSES1fTMir0C","id":"call-c767f7b4-b6fe-4300-988a-60379934b710","metadata":{"shellID":"sh_251d10a4e00167EYIRPvd6pP3l"}}}

data: {"id":"evt_251d1216a001xy5covwmz7hScF","created":1796668989802,"type":"session.inbox.enqueued","location":{"directory":"/home/dev/demo"},"data":{"inboxID":"msg_251d121690011wwUNycrKERvtU","sessionID":"ses_dae2efdf1ffeZKJTrcaYOEjU2R","item":{"type":"user","payload":{"text":"After that, also say banana."},"delivery":"queue"}},"durable":{"aggregateID":"ses_dae2efdf1ffeZKJTrcaYOEjU2R","seq":13,"version":1}}

data: {"id":"evt_251d12944001WdhfBnKL8XzYdE","created":1796668991812,"type":"shell.exited","location":{"directory":"/home/dev/demo"},"data":{"id":"sh_251d10a4e00167EYIRPvd6pP3l","status":"killed"}}

data: {"id":"evt_251d12945001b11P1Ba0fP4XVd","created":1796668991813,"type":"experimental.job.updated","location":{"directory":"/home/dev/demo"},"data":{"info":{"kind":"shell","id":"sh_251d10a4e00167EYIRPvd6pP3l","sessionID":"ses_dae2efdf1ffeZKJTrcaYOEjU2R","status":"completed","title":"sleep 40 && echo done","time":{"started":1796668983889,"completed":1796668991813},"shellID":"sh_251d10a4e00167EYIRPvd6pP3l","command":"sleep 40 && echo done"}}}

data: {"id":"evt_251d12945002vOnQq2TQZcJCP2","created":1796668991813,"type":"session.tool.failed","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae2efdf1ffeZKJTrcaYOEjU2R","assistantMessageID":"msg_251d1022d001XECSES1fTMir0C","id":"call-c767f7b4-b6fe-4300-988a-60379934b710","error":{"type":"tool.execution","message":"[no output; output file: /home/dev/oc/data/opencode/shell/d83ecffe50f33523d8b601cdf9c84aa357f16023/sh_251d10a4e00167EYIRPvd6pP3l.out]\n\nCommand interrupted by the user (shell ID: sh_251d10a4e00167EYIRPvd6pP3l)."},"metadata":{"shellID":"sh_251d10a4e00167EYIRPvd6pP3l","interrupted":true,"truncated":false,"notice":"[no output; output file: /home/dev/oc/data/opencode/shell/d83ecffe50f33523d8b601cdf9c84aa357f16023/sh_251d10a4e00167EYIRPvd6pP3l.out]\n\nCommand interrupted by the user (shell ID: sh_251d10a4e00167EYIRPvd6pP3l)."},"executed":false},"durable":{"aggregateID":"ses_dae2efdf1ffeZKJTrcaYOEjU2R","seq":14,"version":2}}

data: {"id":"evt_251d1294b001mo4mL4pYUHkEZH","created":1796668991819,"type":"session.step.failed","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae2efdf1ffeZKJTrcaYOEjU2R","assistantMessageID":"msg_251d1022d001XECSES1fTMir0C","error":{"type":"aborted","message":"Step interrupted"},"rawFinish":"tool_calls","tokens":{"input":7603,"output":43,"reasoning":94,"cache":{"read":1408,"write":0}},"cost":0,"snapshot":"5dadd1311caf60dbb1c640bf8060a87309319eee","files":[]},"durable":{"aggregateID":"ses_dae2efdf1ffeZKJTrcaYOEjU2R","seq":15,"version":1}}

data: {"id":"evt_251d1294c001zEvUPOtd1R6KdV","created":1796668991820,"type":"session.usage.updated","data":{"sessionID":"ses_dae2efdf1ffeZKJTrcaYOEjU2R","cost":0,"tokens":{"input":7603,"output":43,"reasoning":94,"cache":{"read":1408,"write":0}}}}

data: {"id":"evt_251d1294d001AIjQ5oX2QTCwRZ","created":1796668991821,"type":"session.execution.interrupted","data":{"sessionID":"ses_dae2efdf1ffeZKJTrcaYOEjU2R","reason":"user"},"durable":{"aggregateID":"ses_dae2efdf1ffeZKJTrcaYOEjU2R","seq":16,"version":1}}

data: {"id":"evt_251d1591d001587UbOx3ILQf6j","created":1796669004061,"type":"session.created","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae2ea6e5ffeKc4oz3ZEaSMqJj","slug":"quiet-comet","version":"2.4.5","projectID":"d83ecffe50f33523d8b601cdf9c84aa357f16023","location":{"directory":"/home/dev/demo"},"subpath":"","title":"Cancel run","agent":"build","model":{"id":"deepseek-v4.1-flash-free","providerID":"opencode"}},"durable":{"aggregateID":"ses_dae2ea6e5ffeKc4oz3ZEaSMqJj","seq":0,"version":1}}

data: {"id":"evt_251d1592f001PIO2dizUyRMq5L","created":1796669004079,"type":"session.inbox.enqueued","location":{"directory":"/home/dev/demo"},"data":{"inboxID":"msg_251d1592e001FokUM8rWiHbbqN","sessionID":"ses_dae2ea6e5ffeKc4oz3ZEaSMqJj","item":{"type":"user","payload":{"text":"Use your question tool to ask me two questions at once: (1) which package manager, options npm or pnpm; (2) which licenses I accept, multiple choice: MIT, Apache-2.0, GPL. Then confirm in one sentence."},"delivery":"steer"}},"durable":{"aggregateID":"ses_dae2ea6e5ffeKc4oz3ZEaSMqJj","seq":1,"version":1}}

data: {"id":"evt_251d15931001HFWH4EJomy5e3p","created":1796669004081,"type":"session.execution.started","data":{"sessionID":"ses_dae2ea6e5ffeKc4oz3ZEaSMqJj"},"durable":{"aggregateID":"ses_dae2ea6e5ffeKc4oz3ZEaSMqJj","seq":2,"version":1}}

data: {"id":"evt_251d159370018nQItetwa98Vut","created":1796669004087,"metadata":{"instructions":{"initial":true}},"type":"session.instructions.updated","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae2ea6e5ffeKc4oz3ZEaSMqJj","delta":{}},"durable":{"aggregateID":"ses_dae2ea6e5ffeKc4oz3ZEaSMqJj","seq":3,"version":2}}

data: {"id":"evt_251d15938001gkOKaIpJCTAqrC","created":1796669004088,"type":"session.inbox.delivered","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae2ea6e5ffeKc4oz3ZEaSMqJj","inboxID":"msg_251d1592e001FokUM8rWiHbbqN"},"durable":{"aggregateID":"ses_dae2ea6e5ffeKc4oz3ZEaSMqJj","seq":4,"version":1}}

data: {"id":"evt_251d161ce001kgfTAVEBPlAhcc","created":1796669006286,"type":"session.step.started","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae2ea6e5ffeKc4oz3ZEaSMqJj","agent":"build","model":{"id":"deepseek-v4.1-flash-free","providerID":"opencode","variant":"default"},"assistantMessageID":"msg_251d1593d0013w35IuPnE2xnjc","snapshot":"5dadd1311caf60dbb1c640bf8060a87309319eee","started":1796669004097},"durable":{"aggregateID":"ses_dae2ea6e5ffeKc4oz3ZEaSMqJj","seq":5,"version":1}}

data: {"id":"evt_251d161cf001mrfDsmdmuNpIjX","created":1796669006287,"type":"session.step.first-token","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae2ea6e5ffeKc4oz3ZEaSMqJj","assistantMessageID":"msg_251d1593d0013w35IuPnE2xnjc"},"durable":{"aggregateID":"ses_dae2ea6e5ffeKc4oz3ZEaSMqJj","seq":6,"version":1}}

data: {"id":"evt_251d161d1001u1MTOvKqw8MY4N","created":1796669006289,"type":"session.text.started","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae2ea6e5ffeKc4oz3ZEaSMqJj","assistantMessageID":"msg_251d1593d0013w35IuPnE2xnjc","ordinal":0},"durable":{"aggregateID":"ses_dae2ea6e5ffeKc4oz3ZEaSMqJj","seq":7,"version":1}}

data: {"id":"evt_251d161d20017vX8vDDPTsfZTR","created":1796669006290,"type":"project.updated","location":{"directory":"/home/dev/demo"},"data":{"id":"d83ecffe50f33523d8b601cdf9c84aa357f16023","canonical":"/home/dev/demo","vcs":"git","time":{"created":1796668822352,"updated":1796668822352,"active":1796669006287},"sandboxes":[]}}

data: {"id":"evt_251d16218001kwmtUECNmXkMKv","created":1796669006360,"type":"session.text.delta","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae2ea6e5ffeKc4oz3ZEaSMqJj","assistantMessageID":"msg_251d1593d0013w35IuPnE2xnjc","ordinal":0,"delta":"I'll ask both questions together."}}

data: {"id":"evt_251d16218002ltire4hsuhYHXX","created":1796669006360,"type":"session.tool.input.started","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae2ea6e5ffeKc4oz3ZEaSMqJj","assistantMessageID":"msg_251d1593d0013w35IuPnE2xnjc","id":"call_bc5651feb8ee4289918a5b78","name":"question"},"durable":{"aggregateID":"ses_dae2ea6e5ffeKc4oz3ZEaSMqJj","seq":8,"version":1}}

data: {"id":"evt_251d168c20010ltIkO8Ci5WPf6","created":1796669008066,"type":"session.tool.input.ended","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae2ea6e5ffeKc4oz3ZEaSMqJj","assistantMessageID":"msg_251d1593d0013w35IuPnE2xnjc","id":"call_bc5651feb8ee4289918a5b78","text":"{\"questions\":[{\"question\":\"Which package manager should I use?\",\"header\":\"Package manager\",\"options\":[{\"label\":\"pnpm (Recommended)\",\"description\":\"Fast, disk-efficient; good for monorepos and CI\"},{\"label\":\"npm\",\"description\":\"Bundled with …"},"durable":{"aggregateID":"ses_dae2ea6e5ffeKc4oz3ZEaSMqJj","seq":9,"version":1}}

data: {"id":"evt_251d168c4001uuR1P1iaOomJWT","created":1796669008068,"type":"session.tool.called","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae2ea6e5ffeKc4oz3ZEaSMqJj","assistantMessageID":"msg_251d1593d0013w35IuPnE2xnjc","id":"call_bc5651feb8ee4289918a5b78","input":{"questions":[{"question":"Which package manager should I use?","header":"Package manager","options":[{"label":"pnpm (Recommended)","description":"Fast, disk-efficient; good for monorepos and CI"},{"label":"npm","description":"Bundled with Node.js; maximum compatibility"}]},{"question":"Which licenses do you accept? (Select all that apply)","header":"Accepted licenses","multiple":true,"options":[{"label":"MIT","description":"Permissive, minimal restrictions"},{"label":"Apache-2.0","description":"Permissive, includes an explicit patent grant"},{"label":"GPL","description":"Copyleft; derived works must stay open source"}]}]},"executed":false},"durable":{"aggregateID":"ses_dae2ea6e5ffeKc4oz3ZEaSMqJj","seq":10,"version":1}}

data: {"id":"evt_251d168c5001Ats3M6fJk3p8zv","created":1796669008069,"type":"session.text.ended","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae2ea6e5ffeKc4oz3ZEaSMqJj","assistantMessageID":"msg_251d1593d0013w35IuPnE2xnjc","ordinal":0,"text":"I'll ask both questions together."},"durable":{"aggregateID":"ses_dae2ea6e5ffeKc4oz3ZEaSMqJj","seq":11,"version":1}}

data: {"id":"evt_251d168c6001YuuwY07Ui5GCn2","created":1796669008070,"type":"session.step.streamed","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae2ea6e5ffeKc4oz3ZEaSMqJj","assistantMessageID":"msg_251d1593d0013w35IuPnE2xnjc"},"durable":{"aggregateID":"ses_dae2ea6e5ffeKc4oz3ZEaSMqJj","seq":12,"version":1}}

data: {"id":"evt_251d168c7002R3FK6ae4sL4Hz4","created":1796669008071,"type":"form.created","location":{"directory":"/home/dev/demo"},"data":{"form":{"id":"frm_251d168c7001L02y6Ho8K2cLVC","sessionID":"ses_dae2ea6e5ffeKc4oz3ZEaSMqJj","title":"Questions","metadata":{"kind":"question","tool":{"messageID":"msg_251d1593d0013w35IuPnE2xnjc","id":"call_bc5651feb8ee4289918a5b78"}},"fields":[{"key":"q0","title":"Package manager","description":"Which package manager should I use?","type":"string","options":[{"value":"pnpm (Recommended)","label":"pnpm (Recommended)","description":"Fast, disk-efficient; good for monorepos and CI"},{"value":"npm","label":"npm","description":"Bundled with Node.js; maximum compatibility"}],"custom":true},{"key":"q1","title":"Accepted licenses","description":"Which licenses do you accept? (Select all that apply)","type":"multiselect","options":[{"value":"MIT","label":"MIT","description":"Permissive, minimal restrictions"},{"value":"Apache-2.0","label":"Apache-2.0","description":"Permissive, includes an explicit patent grant"},{"value":"GPL","label":"GPL","description":"Copyleft; derived works must stay open source"}],"custom":true}]}}}

data: {"id":"evt_251d16905001J8cPz1IFwpRcf0","created":1796669008133,"type":"form.cancelled","location":{"directory":"/home/dev/demo"},"data":{"id":"frm_251d168c7001L02y6Ho8K2cLVC","sessionID":"ses_dae2ea6e5ffeKc4oz3ZEaSMqJj"}}

data: {"id":"evt_251d16905002dRoA5U6LBCLRds","created":1796669008133,"type":"session.tool.failed","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae2ea6e5ffeKc4oz3ZEaSMqJj","assistantMessageID":"msg_251d1593d0013w35IuPnE2xnjc","id":"call_bc5651feb8ee4289918a5b78","error":{"type":"tool.execution","message":"Not now"},"executed":false},"durable":{"aggregateID":"ses_dae2ea6e5ffeKc4oz3ZEaSMqJj","seq":13,"version":2}}

data: {"id":"evt_251d1690b0013A1eZhjVnkvIst","created":1796669008139,"type":"session.step.ended","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae2ea6e5ffeKc4oz3ZEaSMqJj","assistantMessageID":"msg_251d1593d0013w35IuPnE2xnjc","finish":"tool-calls","rawFinish":"tool_calls","tokens":{"input":7894,"output":211,"reasoning":0,"cache":{"read":1152,"write":0}},"cost":0,"snapshot":"5dadd1311caf60dbb1c640bf8060a87309319eee","files":[]},"durable":{"aggregateID":"ses_dae2ea6e5ffeKc4oz3ZEaSMqJj","seq":14,"version":1}}

data: {"id":"evt_251d1690d001s0P10NnjVHXD0J","created":1796669008141,"type":"session.usage.updated","data":{"sessionID":"ses_dae2ea6e5ffeKc4oz3ZEaSMqJj","cost":0,"tokens":{"input":7894,"output":211,"reasoning":0,"cache":{"read":1152,"write":0}}}}

data: {"id":"evt_251d16f2b001gh5Anl5tfKVsH3","created":1796669009707,"type":"session.step.started","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae2ea6e5ffeKc4oz3ZEaSMqJj","agent":"build","model":{"id":"deepseek-v4.1-flash-free","providerID":"opencode","variant":"default"},"assistantMessageID":"msg_251d16913001aKQ6WqX8Eb7sLh","snapshot":"5dadd1311caf60dbb1c640bf8060a87309319eee","started":1796669008150},"durable":{"aggregateID":"ses_dae2ea6e5ffeKc4oz3ZEaSMqJj","seq":15,"version":1}}

data: {"id":"evt_251d16f2d001RFcMvyQoaNTZXS","created":1796669009709,"type":"session.step.first-token","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae2ea6e5ffeKc4oz3ZEaSMqJj","assistantMessageID":"msg_251d16913001aKQ6WqX8Eb7sLh"},"durable":{"aggregateID":"ses_dae2ea6e5ffeKc4oz3ZEaSMqJj","seq":16,"version":1}}

data: {"id":"evt_251d16f2e001VEf5cfpRB6mz4c","created":1796669009710,"type":"session.reasoning.started","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae2ea6e5ffeKc4oz3ZEaSMqJj","assistantMessageID":"msg_251d16913001aKQ6WqX8Eb7sLh","ordinal":0,"native":{"reasoningField":"reasoning_content"}},"durable":{"aggregateID":"ses_dae2ea6e5ffeKc4oz3ZEaSMqJj","seq":17,"version":1}}

data: {"id":"evt_251d16f93001QlTVPsFbMTX2WA","created":1796669009811,"type":"session.reasoning.delta","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae2ea6e5ffeKc4oz3ZEaSMqJj","assistantMessageID":"msg_251d16913001aKQ6WqX8Eb7sLh","ordinal":0,"delta":"The question tool returned an error \"Not now\". I should report"}}

data: {"id":"evt_251d16fd7001MhiOZEomBDB86f","created":1796669009879,"type":"session.reasoning.delta","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae2ea6e5ffeKc4oz3ZEaSMqJj","assistantMessageID":"msg_251d16913001aKQ6WqX8Eb7sLh","ordinal":0,"delta":" that."}}

data: {"id":"evt_251d16fd7002IF2yob4qbPCzSJ","created":1796669009879,"type":"session.text.started","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae2ea6e5ffeKc4oz3ZEaSMqJj","assistantMessageID":"msg_251d16913001aKQ6WqX8Eb7sLh","ordinal":0},"durable":{"aggregateID":"ses_dae2ea6e5ffeKc4oz3ZEaSMqJj","seq":18,"version":1}}

data: {"id":"evt_251d1703d001fzv07xVw5mLz0E","created":1796669009981,"type":"session.text.delta","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae2ea6e5ffeKc4oz3ZEaSMqJj","assistantMessageID":"msg_251d16913001aKQ6WqX8Eb7sLh","ordinal":0,"delta":"The question tool returned `Not now"}}

data: {"id":"evt_251d170aa0015cSUhHwoQOQGsB","created":1796669010090,"type":"session.text.delta","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae2ea6e5ffeKc4oz3ZEaSMqJj","assistantMessageID":"msg_251d16913001aKQ6WqX8Eb7sLh","ordinal":0,"delta":"`, so the prompts"}}

data: {"id":"evt_251d1711c001NUmpP837iJ5ib9","created":1796669010204,"type":"session.text.delta","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae2ea6e5ffeKc4oz3ZEaSMqJj","assistantMessageID":"msg_251d16913001aKQ6WqX8Eb7sLh","ordinal":0,"delta":" didn't reach you and I can't confirm any"}}

data: {"id":"evt_251d171a6001cWWVVaxDXbHED5","created":1796669010342,"type":"session.text.delta","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae2ea6e5ffeKc4oz3ZEaSMqJj","assistantMessageID":"msg_251d16913001aKQ6WqX8Eb7sLh","ordinal":0,"delta":" choices yet. Let me know your"}}

data: {"id":"evt_251d172100010tKCBXLX5znb3k","created":1796669010448,"type":"session.text.delta","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae2ea6e5ffeKc4oz3ZEaSMqJj","assistantMessageID":"msg_251d16913001aKQ6WqX8Eb7sLh","ordinal":0,"delta":" package manager (npm or pnpm) and which licenses you accept (MIT,"}}

data: {"id":"evt_251d1727b0010SmpjBZCO9VZFa","created":1796669010555,"type":"session.text.delta","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae2ea6e5ffeKc4oz3ZEaSMqJj","assistantMessageID":"msg_251d16913001aKQ6WqX8Eb7sLh","ordinal":0,"delta":" Apache-2.0, GPL), and I'll proceed."}}

data: {"id":"evt_251d17287001N2PdxS1lPz69lU","created":1796669010567,"type":"session.reasoning.ended","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae2ea6e5ffeKc4oz3ZEaSMqJj","assistantMessageID":"msg_251d16913001aKQ6WqX8Eb7sLh","ordinal":0,"text":"The question tool returned an error \"Not now\". I should report that.","native":{"reasoningField":"reasoning_content"}},"durable":{"aggregateID":"ses_dae2ea6e5ffeKc4oz3ZEaSMqJj","seq":19,"version":1}}

data: {"id":"evt_251d172880015CjGvwGQ32shG0","created":1796669010568,"type":"session.text.ended","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae2ea6e5ffeKc4oz3ZEaSMqJj","assistantMessageID":"msg_251d16913001aKQ6WqX8Eb7sLh","ordinal":0,"text":"The question tool returned `Not now`, so the prompts didn't reach you and I can't confirm any choices yet. Let me know your package manager (npm or pnpm) and which licenses you accept (MIT, Apache-2.0, GPL), and I'll proceed."},"durable":{"aggregateID":"ses_dae2ea6e5ffeKc4oz3ZEaSMqJj","seq":20,"version":1}}

data: {"id":"evt_251d17289001rEno0y64jmlugU","created":1796669010569,"type":"session.step.streamed","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae2ea6e5ffeKc4oz3ZEaSMqJj","assistantMessageID":"msg_251d16913001aKQ6WqX8Eb7sLh"},"durable":{"aggregateID":"ses_dae2ea6e5ffeKc4oz3ZEaSMqJj","seq":21,"version":1}}

data: {"id":"evt_251d1728d001mViCUJf7QHiXrH","created":1796669010573,"type":"session.step.ended","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae2ea6e5ffeKc4oz3ZEaSMqJj","assistantMessageID":"msg_251d16913001aKQ6WqX8Eb7sLh","finish":"stop","rawFinish":"stop","tokens":{"input":326,"output":60,"reasoning":15,"cache":{"read":8960,"write":0}},"cost":0,"snapshot":"5dadd1311caf60dbb1c640bf8060a87309319eee","files":[]},"durable":{"aggregateID":"ses_dae2ea6e5ffeKc4oz3ZEaSMqJj","seq":22,"version":1}}

data: {"id":"evt_251d1728e001fLln6ZYuKWy3uj","created":1796669010574,"type":"session.usage.updated","data":{"sessionID":"ses_dae2ea6e5ffeKc4oz3ZEaSMqJj","cost":0,"tokens":{"input":8220,"output":271,"reasoning":15,"cache":{"read":10112,"write":0}}}}

data: {"id":"evt_251d172900017E5wkbYYaf7uPw","created":1796669010576,"type":"session.execution.succeeded","data":{"sessionID":"ses_dae2ea6e5ffeKc4oz3ZEaSMqJj"},"durable":{"aggregateID":"ses_dae2ea6e5ffeKc4oz3ZEaSMqJj","seq":23,"version":1}}

: heartbeat

data: {"id":"evt_251d1b2e20014CLBEqNu4IwWOA","created":1796669027042,"type":"session.created","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae2e4d1fffeeQiZrXTcOkRW0G","slug":"misty-circuit","version":"2.4.5","projectID":"d83ecffe50f33523d8b601cdf9c84aa357f16023","location":{"directory":"/home/dev/demo"},"subpath":"","title":"Subagent run","agent":"build","model":{"id":"deepseek-v4.1-flash-free","providerID":"opencode"}},"durable":{"aggregateID":"ses_dae2e4d1fffeeQiZrXTcOkRW0G","seq":0,"version":1}}

data: {"id":"evt_251d1b2f3001ZKVWtXr3CIZtol","created":1796669027059,"type":"session.inbox.enqueued","location":{"directory":"/home/dev/demo"},"data":{"inboxID":"msg_251d1b2f2001FLawX2j6YycJgA","sessionID":"ses_dae2e4d1fffeeQiZrXTcOkRW0G","item":{"type":"user","payload":{"text":"Delegate to the explore subagent (via your task/subagent tool) the job of reading README.md and reporting its first line. Then tell me what it found."},"delivery":"steer"}},"durable":{"aggregateID":"ses_dae2e4d1fffeeQiZrXTcOkRW0G","seq":1,"version":1}}

data: {"id":"evt_251d1b2f4001UmdzXL16O3gI8u","created":1796669027060,"type":"session.execution.started","data":{"sessionID":"ses_dae2e4d1fffeeQiZrXTcOkRW0G"},"durable":{"aggregateID":"ses_dae2e4d1fffeeQiZrXTcOkRW0G","seq":2,"version":1}}

data: {"id":"evt_251d1b2f900161PmpBG8HCesBn","created":1796669027065,"metadata":{"instructions":{"initial":true}},"type":"session.instructions.updated","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae2e4d1fffeeQiZrXTcOkRW0G","delta":{}},"durable":{"aggregateID":"ses_dae2e4d1fffeeQiZrXTcOkRW0G","seq":3,"version":2}}

data: {"id":"evt_251d1b2fa0010dy8TArsKfGHoB","created":1796669027066,"type":"session.inbox.delivered","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae2e4d1fffeeQiZrXTcOkRW0G","inboxID":"msg_251d1b2f2001FLawX2j6YycJgA"},"durable":{"aggregateID":"ses_dae2e4d1fffeeQiZrXTcOkRW0G","seq":4,"version":1}}

data: {"id":"evt_251d1bbfd001n0gwJxHL43nmYC","created":1796669029373,"type":"session.step.started","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae2e4d1fffeeQiZrXTcOkRW0G","agent":"build","model":{"id":"deepseek-v4.1-flash-free","providerID":"opencode","variant":"default"},"assistantMessageID":"msg_251d1b2fd001sc6KG731JVckB5","snapshot":"5dadd1311caf60dbb1c640bf8060a87309319eee","started":1796669027073},"durable":{"aggregateID":"ses_dae2e4d1fffeeQiZrXTcOkRW0G","seq":5,"version":1}}

data: {"id":"evt_251d1bbfe001iyaKUe6L3FMOfq","created":1796669029374,"type":"session.step.first-token","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae2e4d1fffeeQiZrXTcOkRW0G","assistantMessageID":"msg_251d1b2fd001sc6KG731JVckB5"},"durable":{"aggregateID":"ses_dae2e4d1fffeeQiZrXTcOkRW0G","seq":6,"version":1}}

data: {"id":"evt_251d1bbff001l2TaxaOysu4Iy9","created":1796669029375,"type":"session.text.started","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae2e4d1fffeeQiZrXTcOkRW0G","assistantMessageID":"msg_251d1b2fd001sc6KG731JVckB5","ordinal":0},"durable":{"aggregateID":"ses_dae2e4d1fffeeQiZrXTcOkRW0G","seq":7,"version":1}}

data: {"id":"evt_251d1bc64001qbGJQhZI2g6QLG","created":1796669029476,"type":"session.text.delta","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae2e4d1fffeeQiZrXTcOkRW0G","assistantMessageID":"msg_251d1b2fd001sc6KG731JVckB5","ordinal":0,"delta":"I'll delegate that to the explore subagent."}}

data: {"id":"evt_251d1bca50013uCMgVT79Ikdui","created":1796669029541,"type":"session.tool.input.started","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae2e4d1fffeeQiZrXTcOkRW0G","assistantMessageID":"msg_251d1b2fd001sc6KG731JVckB5","id":"call_e5358fa1781f414c967dc31d","name":"subagent"},"durable":{"aggregateID":"ses_dae2e4d1fffeeQiZrXTcOkRW0G","seq":8,"version":1}}

data: {"id":"evt_251d1c267001jH6B5fQi0tB4mm","created":1796669031015,"type":"session.tool.input.ended","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae2e4d1fffeeQiZrXTcOkRW0G","assistantMessageID":"msg_251d1b2fd001sc6KG731JVckB5","id":"call_e5358fa1781f414c967dc31d","text":"{\"agent\":\"explore\",\"description\":\"Read README first line\",\"prompt\":\"In the current working directory (/home/dev/demo), read the file README.md and report its first line exactly as written. Thoroughness level: quick. If README.md does not ex…"},"durable":{"aggregateID":"ses_dae2e4d1fffeeQiZrXTcOkRW0G","seq":9,"version":1}}

data: {"id":"evt_251d1c268001p61LU5oLbPEXCK","created":1796669031016,"type":"session.tool.called","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae2e4d1fffeeQiZrXTcOkRW0G","assistantMessageID":"msg_251d1b2fd001sc6KG731JVckB5","id":"call_e5358fa1781f414c967dc31d","input":{"agent":"explore","description":"Read README first line","prompt":"In the current working directory (/home/dev/demo), read the file README.md and report its first line exactly as written. Thoroughness level: quick. If README.md does not exist, say so explicitly and list any files that might be it."},"executed":false},"durable":{"aggregateID":"ses_dae2e4d1fffeeQiZrXTcOkRW0G","seq":10,"version":1}}

data: {"id":"evt_251d1c269001FK8rc3l4Vmch5d","created":1796669031017,"type":"session.text.ended","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae2e4d1fffeeQiZrXTcOkRW0G","assistantMessageID":"msg_251d1b2fd001sc6KG731JVckB5","ordinal":0,"text":"I'll delegate that to the explore subagent."},"durable":{"aggregateID":"ses_dae2e4d1fffeeQiZrXTcOkRW0G","seq":11,"version":1}}

data: {"id":"evt_251d1c26a001gS6fYu0vr7W1y0","created":1796669031018,"type":"session.step.streamed","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae2e4d1fffeeQiZrXTcOkRW0G","assistantMessageID":"msg_251d1b2fd001sc6KG731JVckB5"},"durable":{"aggregateID":"ses_dae2e4d1fffeeQiZrXTcOkRW0G","seq":12,"version":1}}

data: {"id":"evt_251d1c26e001jR4KN2MxvQINvO","created":1796669031022,"type":"session.created","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae2e3d93ffegzaRXhVDEyrghM","slug":"clever-island","version":"2.4.5","projectID":"d83ecffe50f33523d8b601cdf9c84aa357f16023","parentID":"ses_dae2e4d1fffeeQiZrXTcOkRW0G","location":{"directory":"/home/dev/demo"},"subpath":"","title":"Read README first line","agent":"explore","model":{"id":"deepseek-v4.1-flash-free","providerID":"opencode","variant":"default"}},"durable":{"aggregateID":"ses_dae2e3d93ffegzaRXhVDEyrghM","seq":0,"version":1}}

data: {"id":"evt_251d1c26e002i7ZCF3UOoz3MWg","created":1796669031022,"type":"session.tool.progress","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae2e4d1fffeeQiZrXTcOkRW0G","assistantMessageID":"msg_251d1b2fd001sc6KG731JVckB5","id":"call_e5358fa1781f414c967dc31d","metadata":{"sessionID":"ses_dae2e3d93ffegzaRXhVDEyrghM","status":"running"}}}

data: {"id":"evt_251d1c26f002PYQvg4xEaFdbZu","created":1796669031023,"type":"session.inbox.enqueued","location":{"directory":"/home/dev/demo"},"data":{"inboxID":"msg_251d1c26f001ALJYCACxmy2lYm","sessionID":"ses_dae2e3d93ffegzaRXhVDEyrghM","item":{"type":"user","payload":{"text":"You are a subagent spawned by another session.\nIn the current working directory (/home/dev/demo), read the file README.md and report its first line exactly as written. Thoroughness level: quick. If README.md does not exist, say so explicitl…"},"delivery":"steer"}},"durable":{"aggregateID":"ses_dae2e3d93ffegzaRXhVDEyrghM","seq":1,"version":1}}

data: {"id":"evt_251d1c270002G1NwNPzocvsSlP","created":1796669031024,"type":"experimental.job.updated","data":{"info":{"kind":"subagent","id":"ses_dae2e3d93ffegzaRXhVDEyrghM","sessionID":"ses_dae2e4d1fffeeQiZrXTcOkRW0G","status":"running","title":"Read README first line","time":{"started":1796669031024},"childSessionID":"ses_dae2e3d93ffegzaRXhVDEyrghM","agent":"Explore","description":"Read README first line"}}}

data: {"id":"evt_251d1c270003HKbOd8u8tSA5hy","created":1796669031025,"type":"session.tool.success","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae2e4d1fffeeQiZrXTcOkRW0G","assistantMessageID":"msg_251d1b2fd001sc6KG731JVckB5","id":"call_e5358fa1781f414c967dc31d","content":[{"type":"text","text":"The subagent is working in the background (sessionID: ses_dae2e3d93ffegzaRXhVDEyrghM). You will receive a <background-result kind=\"subagent\"> message when it goes idle, and again after each later round of work.\nDO NOT sleep, poll, proactive…"}],"metadata":{"sessionID":"ses_dae2e3d93ffegzaRXhVDEyrghM","status":"running","truncated":false},"executed":false},"durable":{"aggregateID":"ses_dae2e4d1fffeeQiZrXTcOkRW0G","seq":13,"version":2}}

data: {"id":"evt_251d1c272001aI98WSAiNE4Lih","created":1796669031026,"type":"session.execution.started","data":{"sessionID":"ses_dae2e3d93ffegzaRXhVDEyrghM"},"durable":{"aggregateID":"ses_dae2e3d93ffegzaRXhVDEyrghM","seq":2,"version":1}}

data: {"id":"evt_251d1c276001zArQwY5qInTsA7","created":1796669031030,"metadata":{"instructions":{"initial":true}},"type":"session.instructions.updated","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae2e3d93ffegzaRXhVDEyrghM","delta":{}},"durable":{"aggregateID":"ses_dae2e3d93ffegzaRXhVDEyrghM","seq":3,"version":2}}

data: {"id":"evt_251d1c277001ikB6CF7gaUvKGt","created":1796669031031,"type":"session.inbox.delivered","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae2e3d93ffegzaRXhVDEyrghM","inboxID":"msg_251d1c26f001ALJYCACxmy2lYm"},"durable":{"aggregateID":"ses_dae2e3d93ffegzaRXhVDEyrghM","seq":4,"version":1}}

data: {"id":"evt_251d1c28f001fuDGPsn7LlRd0u","created":1796669031055,"type":"session.step.ended","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae2e4d1fffeeQiZrXTcOkRW0G","assistantMessageID":"msg_251d1b2fd001sc6KG731JVckB5","finish":"tool-calls","rawFinish":"tool_calls","tokens":{"input":7875,"output":199,"reasoning":0,"cache":{"read":1152,"write":0}},"cost":0,"snapshot":"5dadd1311caf60dbb1c640bf8060a87309319eee","files":[]},"durable":{"aggregateID":"ses_dae2e4d1fffeeQiZrXTcOkRW0G","seq":14,"version":1}}

data: {"id":"evt_251d1c291001Iu4x0NUnAccY4L","created":1796669031057,"type":"session.usage.updated","data":{"sessionID":"ses_dae2e4d1fffeeQiZrXTcOkRW0G","cost":0,"tokens":{"input":7875,"output":199,"reasoning":0,"cache":{"read":1152,"write":0}}}}

data: {"id":"evt_251d1c72b001cXvf1ysr10Bjjo","created":1796669032235,"type":"session.step.started","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae2e4d1fffeeQiZrXTcOkRW0G","agent":"build","model":{"id":"deepseek-v4.1-flash-free","providerID":"opencode","variant":"default"},"assistantMessageID":"msg_251d1c297001UhTjDSJ9d5Dc67","snapshot":"5dadd1311caf60dbb1c640bf8060a87309319eee","started":1796669031066},"durable":{"aggregateID":"ses_dae2e4d1fffeeQiZrXTcOkRW0G","seq":15,"version":1}}

data: {"id":"evt_251d1c72c001sJWwh3sC6bPLQm","created":1796669032236,"type":"session.step.first-token","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae2e4d1fffeeQiZrXTcOkRW0G","assistantMessageID":"msg_251d1c297001UhTjDSJ9d5Dc67"},"durable":{"aggregateID":"ses_dae2e4d1fffeeQiZrXTcOkRW0G","seq":16,"version":1}}

data: {"id":"evt_251d1c72d001jsBS7QBy878nnO","created":1796669032237,"type":"session.text.started","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae2e4d1fffeeQiZrXTcOkRW0G","assistantMessageID":"msg_251d1c297001UhTjDSJ9d5Dc67","ordinal":0},"durable":{"aggregateID":"ses_dae2e4d1fffeeQiZrXTcOkRW0G","seq":17,"version":1}}

data: {"id":"evt_251d1c79a001aTaqamK0VWi05V","created":1796669032346,"type":"session.text.delta","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae2e4d1fffeeQiZrXTcOkRW0G","assistantMessageID":"msg_251d1c297001UhTjDSJ9d5Dc67","ordinal":0,"delta":"I launched the explore subagent to read README.md and report its first line. I'll pass"}}

data: {"id":"evt_251d1c80e001GBUvhpbuNtzw8e","created":1796669032462,"type":"session.text.delta","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae2e4d1fffeeQiZrXTcOkRW0G","assistantMessageID":"msg_251d1c297001UhTjDSJ9d5Dc67","ordinal":0,"delta":" along what it finds once"}}

data: {"id":"evt_251d1c85c001lT9se8ViIgDz4G","created":1796669032540,"type":"session.step.started","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae2e3d93ffegzaRXhVDEyrghM","agent":"explore","model":{"id":"deepseek-v4.1-flash-free","providerID":"opencode","variant":"default"},"assistantMessageID":"msg_251d1c27b0017kUaN5zFFa5qof","snapshot":"5dadd1311caf60dbb1c640bf8060a87309319eee","started":1796669031038},"durable":{"aggregateID":"ses_dae2e3d93ffegzaRXhVDEyrghM","seq":5,"version":1}}

data: {"id":"evt_251d1c85d001owjQmi7N91VTVj","created":1796669032541,"type":"session.step.first-token","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae2e3d93ffegzaRXhVDEyrghM","assistantMessageID":"msg_251d1c27b0017kUaN5zFFa5qof"},"durable":{"aggregateID":"ses_dae2e3d93ffegzaRXhVDEyrghM","seq":6,"version":1}}

data: {"id":"evt_251d1c85e001HTWx9Aty2hr1lg","created":1796669032542,"type":"session.text.started","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae2e3d93ffegzaRXhVDEyrghM","assistantMessageID":"msg_251d1c27b0017kUaN5zFFa5qof","ordinal":0},"durable":{"aggregateID":"ses_dae2e3d93ffegzaRXhVDEyrghM","seq":7,"version":1}}

data: {"id":"evt_251d1c869001LcnGVNRRNemHvz","created":1796669032553,"type":"session.text.delta","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae2e4d1fffeeQiZrXTcOkRW0G","assistantMessageID":"msg_251d1c297001UhTjDSJ9d5Dc67","ordinal":0,"delta":" it reports back."}}

data: {"id":"evt_251d1c869002tGWJ16xH0nw2ux","created":1796669032553,"type":"session.text.ended","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae2e4d1fffeeQiZrXTcOkRW0G","assistantMessageID":"msg_251d1c297001UhTjDSJ9d5Dc67","ordinal":0,"text":"I launched the explore subagent to read README.md and report its first line. I'll pass along what it finds once it reports back."},"durable":{"aggregateID":"ses_dae2e4d1fffeeQiZrXTcOkRW0G","seq":18,"version":1}}

data: {"id":"evt_251d1c86a001oBbvdcKU3sHeOZ","created":1796669032554,"type":"session.step.streamed","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae2e4d1fffeeQiZrXTcOkRW0G","assistantMessageID":"msg_251d1c297001UhTjDSJ9d5Dc67"},"durable":{"aggregateID":"ses_dae2e4d1fffeeQiZrXTcOkRW0G","seq":19,"version":1}}

data: {"id":"evt_251d1c86e001JLHsXES0SjWrrx","created":1796669032558,"type":"session.step.ended","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae2e4d1fffeeQiZrXTcOkRW0G","assistantMessageID":"msg_251d1c297001UhTjDSJ9d5Dc67","finish":"stop","rawFinish":"stop","tokens":{"input":395,"output":31,"reasoning":0,"cache":{"read":8960,"write":0}},"cost":0,"snapshot":"5dadd1311caf60dbb1c640bf8060a87309319eee","files":[]},"durable":{"aggregateID":"ses_dae2e4d1fffeeQiZrXTcOkRW0G","seq":20,"version":1}}

data: {"id":"evt_251d1c86f001lV3lEWZ4hSAN1j","created":1796669032559,"type":"session.usage.updated","data":{"sessionID":"ses_dae2e4d1fffeeQiZrXTcOkRW0G","cost":0,"tokens":{"input":8270,"output":230,"reasoning":0,"cache":{"read":10112,"write":0}}}}

data: {"id":"evt_251d1c8710010E1xz12jfbKbks","created":1796669032561,"type":"session.execution.succeeded","data":{"sessionID":"ses_dae2e4d1fffeeQiZrXTcOkRW0G"},"durable":{"aggregateID":"ses_dae2e4d1fffeeQiZrXTcOkRW0G","seq":21,"version":1}}

data: {"id":"evt_251d1c8c3001l6q8Sl2RABPo7R","created":1796669032643,"type":"session.text.delta","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae2e3d93ffegzaRXhVDEyrghM","assistantMessageID":"msg_251d1c27b0017kUaN5zFFa5qof","ordinal":0,"delta":"I'll read the README.md file in the current working directory."}}

data: {"id":"evt_251d1c8f6001VBrrnvTaDSZiE8","created":1796669032694,"type":"session.tool.input.started","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae2e3d93ffegzaRXhVDEyrghM","assistantMessageID":"msg_251d1c27b0017kUaN5zFFa5qof","id":"call_691288273a114c5fa336d546","name":"read"},"durable":{"aggregateID":"ses_dae2e3d93ffegzaRXhVDEyrghM","seq":8,"version":1}}

data: {"id":"evt_251d1cbd400143qzWs60K22N4P","created":1796669033428,"type":"session.tool.input.ended","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae2e3d93ffegzaRXhVDEyrghM","assistantMessageID":"msg_251d1c27b0017kUaN5zFFa5qof","id":"call_691288273a114c5fa336d546","text":"{\"path\":\"/home/dev/demo/README.md\",\"limit\":5}"},"durable":{"aggregateID":"ses_dae2e3d93ffegzaRXhVDEyrghM","seq":9,"version":1}}

data: {"id":"evt_251d1cbd5001TGbUQcGl4LMg6f","created":1796669033429,"type":"session.tool.called","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae2e3d93ffegzaRXhVDEyrghM","assistantMessageID":"msg_251d1c27b0017kUaN5zFFa5qof","id":"call_691288273a114c5fa336d546","input":{"path":"/home/dev/demo/README.md","limit":5},"executed":false},"durable":{"aggregateID":"ses_dae2e3d93ffegzaRXhVDEyrghM","seq":10,"version":1}}

data: {"id":"evt_251d1cbd6001S1ATTn5nkto4Kh","created":1796669033430,"type":"session.text.ended","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae2e3d93ffegzaRXhVDEyrghM","assistantMessageID":"msg_251d1c27b0017kUaN5zFFa5qof","ordinal":0,"text":"I'll read the README.md file in the current working directory."},"durable":{"aggregateID":"ses_dae2e3d93ffegzaRXhVDEyrghM","seq":11,"version":1}}

data: {"id":"evt_251d1cbd7001Te1rAANBcJ6vxB","created":1796669033431,"type":"session.step.streamed","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae2e3d93ffegzaRXhVDEyrghM","assistantMessageID":"msg_251d1c27b0017kUaN5zFFa5qof"},"durable":{"aggregateID":"ses_dae2e3d93ffegzaRXhVDEyrghM","seq":12,"version":1}}

data: {"id":"evt_251d1cbd9001gYrccEiEGofWPb","created":1796669033433,"type":"session.tool.success","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae2e3d93ffegzaRXhVDEyrghM","assistantMessageID":"msg_251d1c27b0017kUaN5zFFa5qof","id":"call_691288273a114c5fa336d546","content":[{"type":"text","text":"Read file /home/dev/demo/README.md, lines 1-1\n1: # demo"}],"metadata":{"truncated":false},"executed":false},"durable":{"aggregateID":"ses_dae2e3d93ffegzaRXhVDEyrghM","seq":13,"version":2}}

data: {"id":"evt_251d1cbde001jTyoQFG9EX5r5h","created":1796669033438,"type":"session.step.ended","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae2e3d93ffegzaRXhVDEyrghM","assistantMessageID":"msg_251d1c27b0017kUaN5zFFa5qof","finish":"tool-calls","rawFinish":"tool_calls","tokens":{"input":2582,"output":137,"reasoning":0,"cache":{"read":0,"write":0}},"cost":0,"snapshot":"5dadd1311caf60dbb1c640bf8060a87309319eee","files":[]},"durable":{"aggregateID":"ses_dae2e3d93ffegzaRXhVDEyrghM","seq":14,"version":1}}

data: {"id":"evt_251d1cbdf001NDyu94xsVgJEGE","created":1796669033439,"type":"session.usage.updated","data":{"sessionID":"ses_dae2e3d93ffegzaRXhVDEyrghM","cost":0,"tokens":{"input":2582,"output":137,"reasoning":0,"cache":{"read":0,"write":0}}}}

data: {"id":"evt_251d1d1bb001xWmcVuUSFrslE0","created":1796669034939,"type":"session.step.started","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae2e3d93ffegzaRXhVDEyrghM","agent":"explore","model":{"id":"deepseek-v4.1-flash-free","providerID":"opencode","variant":"default"},"assistantMessageID":"msg_251d1cbe5001JnnHKZ8HvDFNdg","snapshot":"5dadd1311caf60dbb1c640bf8060a87309319eee","started":1796669033448},"durable":{"aggregateID":"ses_dae2e3d93ffegzaRXhVDEyrghM","seq":15,"version":1}}

data: {"id":"evt_251d1d1bc001rqR0aRdHvkpZRF","created":1796669034940,"type":"session.step.first-token","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae2e3d93ffegzaRXhVDEyrghM","assistantMessageID":"msg_251d1cbe5001JnnHKZ8HvDFNdg"},"durable":{"aggregateID":"ses_dae2e3d93ffegzaRXhVDEyrghM","seq":16,"version":1}}

data: {"id":"evt_251d1d1bd001WOQ6X1ABEgWe0w","created":1796669034941,"type":"session.text.started","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae2e3d93ffegzaRXhVDEyrghM","assistantMessageID":"msg_251d1cbe5001JnnHKZ8HvDFNdg","ordinal":0},"durable":{"aggregateID":"ses_dae2e3d93ffegzaRXhVDEyrghM","seq":17,"version":1}}

data: {"id":"evt_251d1d222001hy4buCSbGUb26d","created":1796669035042,"type":"session.text.delta","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae2e3d93ffegzaRXhVDEyrghM","assistantMessageID":"msg_251d1cbe5001JnnHKZ8HvDFNdg","ordinal":0,"delta":"README.md exists at `/home/dev/"}}

data: {"id":"evt_251d1d2b1001u6QXUIQDunn8Ho","created":1796669035185,"type":"session.text.delta","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae2e3d93ffegzaRXhVDEyrghM","assistantMessageID":"msg_251d1cbe5001JnnHKZ8HvDFNdg","ordinal":0,"delta":""}}

data: {"id":"evt_251d1d36b001HNLK7dEWRiufin","created":1796669035371,"type":"session.text.delta","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae2e3d93ffegzaRXhVDEyrghM","assistantMessageID":"msg_251d1cbe5001JnnHKZ8HvDFNdg","ordinal":0,"delta":""}}

data: {"id":"evt_251d1d3d6001jIGBwhvlRAF8DA","created":1796669035478,"type":"session.text.delta","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae2e3d93ffegzaRXhVDEyrghM","assistantMessageID":"msg_251d1cbe5001JnnHKZ8HvDFNdg","ordinal":0,"delta":"demo"}}

data: {"id":"evt_251d1d403001sInQn486OiZjvn","created":1796669035523,"type":"session.text.delta","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae2e3d93ffegzaRXhVDEyrghM","assistantMessageID":"msg_251d1cbe5001JnnHKZ8HvDFNdg","ordinal":0,"delta":"/README.md`.\n\nIts first line, exactly as written:\n\n```\n# demo\n```"}}

data: {"id":"evt_251d1d4040014GFjaOIAgW9jYJ","created":1796669035524,"type":"session.text.ended","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae2e3d93ffegzaRXhVDEyrghM","assistantMessageID":"msg_251d1cbe5001JnnHKZ8HvDFNdg","ordinal":0,"text":"README.md exists at `/home/dev/demo/README.md`.\n\nIts first line, exactly as written:\n\n```\n# demo\n```"},"durable":{"aggregateID":"ses_dae2e3d93ffegzaRXhVDEyrghM","seq":18,"version":1}}

data: {"id":"evt_251d1d405001Ejxfg27zE1wxs6","created":1796669035525,"type":"session.step.streamed","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae2e3d93ffegzaRXhVDEyrghM","assistantMessageID":"msg_251d1cbe5001JnnHKZ8HvDFNdg"},"durable":{"aggregateID":"ses_dae2e3d93ffegzaRXhVDEyrghM","seq":19,"version":1}}

data: {"id":"evt_251d1d40b001zC2QSu60cXIGGe","created":1796669035531,"type":"session.step.ended","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae2e3d93ffegzaRXhVDEyrghM","assistantMessageID":"msg_251d1cbe5001JnnHKZ8HvDFNdg","finish":"stop","rawFinish":"stop","tokens":{"input":254,"output":91,"reasoning":0,"cache":{"read":2560,"write":0}},"cost":0,"snapshot":"5dadd1311caf60dbb1c640bf8060a87309319eee","files":[]},"durable":{"aggregateID":"ses_dae2e3d93ffegzaRXhVDEyrghM","seq":20,"version":1}}

data: {"id":"evt_251d1d40c0010eAufyqhW07qi5","created":1796669035532,"type":"session.usage.updated","data":{"sessionID":"ses_dae2e3d93ffegzaRXhVDEyrghM","cost":0,"tokens":{"input":2836,"output":228,"reasoning":0,"cache":{"read":2560,"write":0}}}}

data: {"id":"evt_251d1d40e001K3uAZBPOoPBP9D","created":1796669035534,"type":"session.execution.succeeded","data":{"sessionID":"ses_dae2e3d93ffegzaRXhVDEyrghM"},"durable":{"aggregateID":"ses_dae2e3d93ffegzaRXhVDEyrghM","seq":21,"version":1}}

data: {"id":"evt_251d1d411001EQRnAUVEcYdsT8","created":1796669035537,"type":"session.inbox.enqueued","data":{"inboxID":"msg_251d1c270001446nsQiNzMp9aq","sessionID":"ses_dae2e4d1fffeeQiZrXTcOkRW0G","item":{"type":"synthetic","payload":{"text":"<background-result kind=\"subagent\" sessionID=\"ses_dae2e3d93ffegzaRXhVDEyrghM\" state=\"completed\" description=\"Read README first line\">\nREADME.md exists at `/home/dev/demo/README.md`.\n\nIts first line, exactly as written:\n\n```\n# demo\n```\n</bac…","description":"Read README first line","metadata":{"source":"subagent","childID":"ses_dae2e3d93ffegzaRXhVDEyrghM","agent":"Explore","state":"completed"}},"delivery":"steer"}},"durable":{"aggregateID":"ses_dae2e4d1fffeeQiZrXTcOkRW0G","seq":22,"version":1}}

data: {"id":"evt_251d1d413001tmLbnT6QoMOzVb","created":1796669035539,"type":"experimental.job.updated","data":{"info":{"kind":"subagent","id":"ses_dae2e3d93ffegzaRXhVDEyrghM","sessionID":"ses_dae2e4d1fffeeQiZrXTcOkRW0G","status":"completed","title":"Read README first line","time":{"started":1796669031024,"completed":1796669035539},"childSessionID":"ses_dae2e3d93ffegzaRXhVDEyrghM","agent":"Explore","description":"Read README first line"}}}

data: {"id":"evt_251d1d41300277nIwqgq3jXrwD","created":1796669035539,"type":"session.execution.started","data":{"sessionID":"ses_dae2e4d1fffeeQiZrXTcOkRW0G"},"durable":{"aggregateID":"ses_dae2e4d1fffeeQiZrXTcOkRW0G","seq":23,"version":1}}

data: {"id":"evt_251d1d417001OBfopHHesA90z9","created":1796669035543,"type":"session.inbox.delivered","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae2e4d1fffeeQiZrXTcOkRW0G","inboxID":"msg_251d1c270001446nsQiNzMp9aq"},"durable":{"aggregateID":"ses_dae2e4d1fffeeQiZrXTcOkRW0G","seq":24,"version":1}}

data: {"id":"evt_251d1d8e6001WGMoS4fxhYMyeE","created":1796669036774,"type":"session.step.started","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae2e4d1fffeeQiZrXTcOkRW0G","agent":"build","model":{"id":"deepseek-v4.1-flash-free","providerID":"opencode","variant":"default"},"assistantMessageID":"msg_251d1d41b001mqS1ca2YoJa8y6","snapshot":"5dadd1311caf60dbb1c640bf8060a87309319eee","started":1796669035551},"durable":{"aggregateID":"ses_dae2e4d1fffeeQiZrXTcOkRW0G","seq":25,"version":1}}

data: {"id":"evt_251d1d8e80017bLoTRrLPn3Kad","created":1796669036776,"type":"session.step.first-token","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae2e4d1fffeeQiZrXTcOkRW0G","assistantMessageID":"msg_251d1d41b001mqS1ca2YoJa8y6"},"durable":{"aggregateID":"ses_dae2e4d1fffeeQiZrXTcOkRW0G","seq":26,"version":1}}

data: {"id":"evt_251d1d8e90010HqSZqPGVAHi4w","created":1796669036777,"type":"session.text.started","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae2e4d1fffeeQiZrXTcOkRW0G","assistantMessageID":"msg_251d1d41b001mqS1ca2YoJa8y6","ordinal":0},"durable":{"aggregateID":"ses_dae2e4d1fffeeQiZrXTcOkRW0G","seq":27,"version":1}}

data: {"id":"evt_251d1d94e001Qu1f6dtjJKJ5DN","created":1796669036878,"type":"session.text.delta","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae2e4d1fffeeQiZrXTcOkRW0G","assistantMessageID":"msg_251d1d41b001mqS1ca2YoJa8y6","ordinal":0,"delta":"The explore subagent found `README.md` in the project directory,"}}

data: {"id":"evt_251d1d9cd00146LuBQM6mHl6ZX","created":1796669037005,"type":"session.text.delta","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae2e4d1fffeeQiZrXTcOkRW0G","assistantMessageID":"msg_251d1d41b001mqS1ca2YoJa8y6","ordinal":0,"delta":" and its first line is:\n\n```\n# demo\n```\n\nSo it's just a"}}

data: {"id":"evt_251d1da3b001QaqmvvV0tvMjEF","created":1796669037115,"type":"session.text.delta","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae2e4d1fffeeQiZrXTcOkRW0G","assistantMessageID":"msg_251d1d41b001mqS1ca2YoJa8y6","ordinal":0,"delta":" top-level heading naming the project \""}}

data: {"id":"evt_251d1da50001nOkfSmlSNyHQaF","created":1796669037136,"type":"session.text.delta","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae2e4d1fffeeQiZrXTcOkRW0G","assistantMessageID":"msg_251d1d41b001mqS1ca2YoJa8y6","ordinal":0,"delta":"demo\"."}}

data: {"id":"evt_251d1da50002Fb511zxJVbcCWB","created":1796669037136,"type":"session.text.ended","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae2e4d1fffeeQiZrXTcOkRW0G","assistantMessageID":"msg_251d1d41b001mqS1ca2YoJa8y6","ordinal":0,"text":"The explore subagent found `README.md` in the project directory, and its first line is:\n\n```\n# demo\n```\n\nSo it's just a top-level heading naming the project \"demo\"."},"durable":{"aggregateID":"ses_dae2e4d1fffeeQiZrXTcOkRW0G","seq":28,"version":1}}

data: {"id":"evt_251d1da52001aA5Mouo9ouC44E","created":1796669037138,"type":"session.step.streamed","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae2e4d1fffeeQiZrXTcOkRW0G","assistantMessageID":"msg_251d1d41b001mqS1ca2YoJa8y6"},"durable":{"aggregateID":"ses_dae2e4d1fffeeQiZrXTcOkRW0G","seq":29,"version":1}}

data: {"id":"evt_251d1da570010t0yzCLaLrSp3T","created":1796669037143,"type":"session.step.ended","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae2e4d1fffeeQiZrXTcOkRW0G","assistantMessageID":"msg_251d1d41b001mqS1ca2YoJa8y6","finish":"stop","rawFinish":"stop","tokens":{"input":180,"output":41,"reasoning":0,"cache":{"read":9344,"write":0}},"cost":0,"snapshot":"5dadd1311caf60dbb1c640bf8060a87309319eee","files":[]},"durable":{"aggregateID":"ses_dae2e4d1fffeeQiZrXTcOkRW0G","seq":30,"version":1}}

data: {"id":"evt_251d1da58001TSrN3xcSccJMcA","created":1796669037144,"type":"session.usage.updated","data":{"sessionID":"ses_dae2e4d1fffeeQiZrXTcOkRW0G","cost":0,"tokens":{"input":8450,"output":271,"reasoning":0,"cache":{"read":19456,"write":0}}}}

data: {"id":"evt_251d1da5a001Npu15lh27ts6ql","created":1796669037146,"type":"session.execution.succeeded","data":{"sessionID":"ses_dae2e4d1fffeeQiZrXTcOkRW0G"},"durable":{"aggregateID":"ses_dae2e4d1fffeeQiZrXTcOkRW0G","seq":31,"version":1}}

: heartbeat

: heartbeat

: heartbeat

: heartbeat

: heartbeat

: heartbeat

: heartbeat

: heartbeat

: heartbeat

: heartbeat

: heartbeat

data: {"id":"evt_251e17453001BLNUS205IroHoT","created":1796670059603,"type":"session.created","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae1e8bafffeqBxkd3I0V5u1Gn","slug":"glowing-forest","version":"2.4.5","projectID":"d83ecffe50f33523d8b601cdf9c84aa357f16023","location":{"directory":"/home/dev/demo"},"subpath":"","title":"Engine test","model":{"id":"deepseek-v4.1-flash-free","providerID":"opencode"}},"durable":{"aggregateID":"ses_dae1e8bafffeqBxkd3I0V5u1Gn","seq":0,"version":1}}

data: {"id":"evt_251e17456001r3wmw0CUL1G628","created":1796670059606,"type":"project.updated","data":{"id":"d83ecffe50f33523d8b601cdf9c84aa357f16023","canonical":"/home/dev/demo","vcs":"git","time":{"created":1796668822352,"updated":1796668822352,"active":1796670059604},"sandboxes":[]}}

data: {"id":"evt_251e17460001gQke9DJA8iDCbi","created":1796670059616,"type":"session.permissions","data":{"sessionID":"ses_dae1e8bafffeqBxkd3I0V5u1Gn","permissions":[{"action":"shell","resource":"*","effect":"ask"}]},"durable":{"aggregateID":"ses_dae1e8bafffeqBxkd3I0V5u1Gn","seq":1,"version":1}}

data: {"id":"evt_251e174d4001ERBXkKbrRPVj6M","created":1796670059732,"type":"session.inbox.enqueued","location":{"directory":"/home/dev/demo"},"data":{"inboxID":"msg_251e174d2001pXGISFEgnOzsi4","sessionID":"ses_dae1e8bafffeqBxkd3I0V5u1Gn","item":{"type":"user","payload":{"text":"Use the shell tool to run `git status --short`, then reply in one sentence."},"delivery":"steer"}},"durable":{"aggregateID":"ses_dae1e8bafffeqBxkd3I0V5u1Gn","seq":2,"version":1}}

data: {"id":"evt_251e174d7001oePX3t9eDM8HKv","created":1796670059735,"type":"session.execution.started","data":{"sessionID":"ses_dae1e8bafffeqBxkd3I0V5u1Gn"},"durable":{"aggregateID":"ses_dae1e8bafffeqBxkd3I0V5u1Gn","seq":3,"version":1}}

data: {"id":"evt_251e174e20016BF3uaX2tKS6Fr","created":1796670059746,"metadata":{"instructions":{"initial":true}},"type":"session.instructions.updated","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae1e8bafffeqBxkd3I0V5u1Gn","delta":{}},"durable":{"aggregateID":"ses_dae1e8bafffeqBxkd3I0V5u1Gn","seq":4,"version":2}}

data: {"id":"evt_251e174e40017fKPuDnPqpwbaW","created":1796670059748,"type":"session.inbox.delivered","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae1e8bafffeqBxkd3I0V5u1Gn","inboxID":"msg_251e174d2001pXGISFEgnOzsi4"},"durable":{"aggregateID":"ses_dae1e8bafffeqBxkd3I0V5u1Gn","seq":5,"version":1}}

data: {"id":"evt_251e17d0c0017aSRHgnczA0P6W","created":1796670061836,"type":"session.step.started","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae1e8bafffeqBxkd3I0V5u1Gn","agent":"build","model":{"id":"deepseek-v4.1-flash-free","providerID":"opencode","variant":"default"},"assistantMessageID":"msg_251e174ec001k5LD4qLwkCOUiF","snapshot":"5dadd1311caf60dbb1c640bf8060a87309319eee","started":1796670059761},"durable":{"aggregateID":"ses_dae1e8bafffeqBxkd3I0V5u1Gn","seq":6,"version":1}}

data: {"id":"evt_251e17d0e0015Cpn7LiYC2FWe6","created":1796670061838,"type":"session.step.first-token","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae1e8bafffeqBxkd3I0V5u1Gn","assistantMessageID":"msg_251e174ec001k5LD4qLwkCOUiF"},"durable":{"aggregateID":"ses_dae1e8bafffeqBxkd3I0V5u1Gn","seq":7,"version":1}}

data: {"id":"evt_251e17d10001iMAh2NGT9Yenai","created":1796670061840,"type":"session.tool.input.started","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae1e8bafffeqBxkd3I0V5u1Gn","assistantMessageID":"msg_251e174ec001k5LD4qLwkCOUiF","id":"call_ad71ae7aafd14d8fb578fef7","name":"shell"},"durable":{"aggregateID":"ses_dae1e8bafffeqBxkd3I0V5u1Gn","seq":8,"version":1}}

data: {"id":"evt_251e17dcb001d7i67bgUzxkjNn","created":1796670062027,"type":"session.tool.input.ended","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae1e8bafffeqBxkd3I0V5u1Gn","assistantMessageID":"msg_251e174ec001k5LD4qLwkCOUiF","id":"call_ad71ae7aafd14d8fb578fef7","text":"{\"command\":\"git status --short\"}"},"durable":{"aggregateID":"ses_dae1e8bafffeqBxkd3I0V5u1Gn","seq":9,"version":1}}

data: {"id":"evt_251e17dd4001GxlN4OEcU8Ov4A","created":1796670062037,"type":"session.tool.called","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae1e8bafffeqBxkd3I0V5u1Gn","assistantMessageID":"msg_251e174ec001k5LD4qLwkCOUiF","id":"call_ad71ae7aafd14d8fb578fef7","input":{"command":"git status --short"},"executed":false},"durable":{"aggregateID":"ses_dae1e8bafffeqBxkd3I0V5u1Gn","seq":10,"version":1}}

data: {"id":"evt_251e17dd7001vnNSPpiLUeoH6Z","created":1796670062039,"type":"session.step.streamed","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae1e8bafffeqBxkd3I0V5u1Gn","assistantMessageID":"msg_251e174ec001k5LD4qLwkCOUiF"},"durable":{"aggregateID":"ses_dae1e8bafffeqBxkd3I0V5u1Gn","seq":11,"version":1}}

data: {"id":"evt_251e17de4002bfFImFa8iLgytA","created":1796670062052,"type":"permission.asked","location":{"directory":"/home/dev/demo"},"data":{"id":"per_251e17de40011IyQ0hFTu2eUrr","sessionID":"ses_dae1e8bafffeqBxkd3I0V5u1Gn","action":"shell","resources":["git status --short"],"save":["git status *"],"source":{"type":"tool","messageID":"msg_251e174ec001k5LD4qLwkCOUiF","id":"call_ad71ae7aafd14d8fb578fef7"}}}

: heartbeat

data: {"id":"evt_251e27f42001BGsqL5yCFC9Q30","created":1796670127938,"type":"permission.replied","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae1e8bafffeqBxkd3I0V5u1Gn","requestID":"per_251e17de40011IyQ0hFTu2eUrr","reply":"once"}}

data: {"id":"evt_251e27f4a001WGBfwPeNSxvTwS","created":1796670127946,"type":"shell.created","location":{"directory":"/home/dev/demo"},"data":{"info":{"id":"sh_251e27f430019xqFKyuOU9qBvL","status":"running","command":"git status --short","cwd":"/home/dev/demo","shell":"/usr/bin/bash","file":"/home/dev/oc/data/opencode/shell/d83ecffe50f33523d8b601cdf9c84aa357f16023/sh_251e27f430019xqFKyuOU9qBvL.out","metadata":{"sessionID":"ses_dae1e8bafffeqBxkd3I0V5u1Gn","callID":"call_ad71ae7aafd14d8fb578fef7"},"time":{"started":1796670127944},"pid":504479}}}

data: {"id":"evt_251e27f4a002x7VQpyz2GjEZao","created":1796670127946,"type":"session.tool.progress","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae1e8bafffeqBxkd3I0V5u1Gn","assistantMessageID":"msg_251e174ec001k5LD4qLwkCOUiF","id":"call_ad71ae7aafd14d8fb578fef7","metadata":{"shellID":"sh_251e27f430019xqFKyuOU9qBvL"}}}

data: {"id":"evt_251e27f4c001qBVv9SkkmYS1Nr","created":1796670127949,"type":"shell.exited","location":{"directory":"/home/dev/demo"},"data":{"id":"sh_251e27f430019xqFKyuOU9qBvL","exit":0,"status":"exited"}}

data: {"id":"evt_251e27f4e001Pe3g7DQ1DmKieu","created":1796670127950,"type":"session.tool.success","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae1e8bafffeqBxkd3I0V5u1Gn","assistantMessageID":"msg_251e174ec001k5LD4qLwkCOUiF","id":"call_ad71ae7aafd14d8fb578fef7","content":[{"type":"text","text":"?? README.md\n"}],"metadata":{"status":"completed","truncated":false,"exit":0},"executed":false},"durable":{"aggregateID":"ses_dae1e8bafffeqBxkd3I0V5u1Gn","seq":12,"version":2}}

data: {"id":"evt_251e27f510019dGl6cqkAKlqSY","created":1796670127953,"type":"experimental.job.updated","location":{"directory":"/home/dev/demo"},"data":{"info":{"kind":"shell","id":"sh_251e27f430019xqFKyuOU9qBvL","sessionID":"ses_dae1e8bafffeqBxkd3I0V5u1Gn","status":"completed","title":"git status --short","time":{"started":1796670127946,"completed":1796670127949},"shellID":"sh_251e27f430019xqFKyuOU9qBvL","command":"git status --short"}}}

data: {"id":"evt_251e27f520013wUU3emVLu38E0","created":1796670127955,"type":"project.updated","location":{"directory":"/home/dev/demo"},"data":{"id":"d83ecffe50f33523d8b601cdf9c84aa357f16023","canonical":"/home/dev/demo","vcs":"git","time":{"created":1796668822352,"updated":1796668822352,"active":1796670127953},"sandboxes":[]}}

data: {"id":"evt_251e27f5a001QV5IWehtYYJplo","created":1796670127962,"type":"session.step.ended","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae1e8bafffeqBxkd3I0V5u1Gn","assistantMessageID":"msg_251e174ec001k5LD4qLwkCOUiF","finish":"tool-calls","rawFinish":"tool_calls","tokens":{"input":7859,"output":41,"reasoning":0,"cache":{"read":1152,"write":0}},"cost":0,"snapshot":"5dadd1311caf60dbb1c640bf8060a87309319eee","files":[]},"durable":{"aggregateID":"ses_dae1e8bafffeqBxkd3I0V5u1Gn","seq":13,"version":1}}

data: {"id":"evt_251e27f5c001SCsCnNqiQutuOi","created":1796670127964,"type":"session.usage.updated","data":{"sessionID":"ses_dae1e8bafffeqBxkd3I0V5u1Gn","cost":0,"tokens":{"input":7859,"output":41,"reasoning":0,"cache":{"read":1152,"write":0}}}}

data: {"id":"evt_251e2835a001lOYFcva2v8E21F","created":1796670128986,"type":"session.step.started","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae1e8bafffeqBxkd3I0V5u1Gn","agent":"build","model":{"id":"deepseek-v4.1-flash-free","providerID":"opencode","variant":"default"},"assistantMessageID":"msg_251e27f66001n23DO4wCZSWCHq","snapshot":"5dadd1311caf60dbb1c640bf8060a87309319eee","started":1796670127980},"durable":{"aggregateID":"ses_dae1e8bafffeqBxkd3I0V5u1Gn","seq":14,"version":1}}

data: {"id":"evt_251e2835c001Rf0xOpJkwRpE77","created":1796670128988,"type":"session.step.first-token","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae1e8bafffeqBxkd3I0V5u1Gn","assistantMessageID":"msg_251e27f66001n23DO4wCZSWCHq"},"durable":{"aggregateID":"ses_dae1e8bafffeqBxkd3I0V5u1Gn","seq":15,"version":1}}

data: {"id":"evt_251e2835d001KdpiMuMrBNqnxd","created":1796670128989,"type":"session.text.started","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae1e8bafffeqBxkd3I0V5u1Gn","assistantMessageID":"msg_251e27f66001n23DO4wCZSWCHq","ordinal":0},"durable":{"aggregateID":"ses_dae1e8bafffeqBxkd3I0V5u1Gn","seq":16,"version":1}}

data: {"id":"evt_251e283c2001zGh9Typ196AIt6","created":1796670129090,"type":"session.text.delta","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae1e8bafffeqBxkd3I0V5u1Gn","assistantMessageID":"msg_251e27f66001n23DO4wCZSWCHq","ordinal":0,"delta":"`git status --short` shows one untracked file,"}}

data: {"id":"evt_251e2841e001U8wTZPBkvzmqCK","created":1796670129182,"type":"session.text.delta","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae1e8bafffeqBxkd3I0V5u1Gn","assistantMessageID":"msg_251e27f66001n23DO4wCZSWCHq","ordinal":0,"delta":" `README.md`, and no other changes."}}

data: {"id":"evt_251e2841e002VnoKDP9nAydrhz","created":1796670129182,"type":"session.text.ended","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae1e8bafffeqBxkd3I0V5u1Gn","assistantMessageID":"msg_251e27f66001n23DO4wCZSWCHq","ordinal":0,"text":"`git status --short` shows one untracked file, `README.md`, and no other changes."},"durable":{"aggregateID":"ses_dae1e8bafffeqBxkd3I0V5u1Gn","seq":17,"version":1}}

data: {"id":"evt_251e28420001ct6OYNVPzZ0ae4","created":1796670129184,"type":"session.step.streamed","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae1e8bafffeqBxkd3I0V5u1Gn","assistantMessageID":"msg_251e27f66001n23DO4wCZSWCHq"},"durable":{"aggregateID":"ses_dae1e8bafffeqBxkd3I0V5u1Gn","seq":18,"version":1}}

data: {"id":"evt_251e28427001mXeJYzivLtdhuf","created":1796670129191,"type":"session.step.ended","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae1e8bafffeqBxkd3I0V5u1Gn","assistantMessageID":"msg_251e27f66001n23DO4wCZSWCHq","finish":"stop","rawFinish":"stop","tokens":{"input":108,"output":24,"reasoning":0,"cache":{"read":8960,"write":0}},"cost":0,"snapshot":"5dadd1311caf60dbb1c640bf8060a87309319eee","files":[]},"durable":{"aggregateID":"ses_dae1e8bafffeqBxkd3I0V5u1Gn","seq":19,"version":1}}

data: {"id":"evt_251e28429001EgwA2bHHJutTxu","created":1796670129193,"type":"session.usage.updated","data":{"sessionID":"ses_dae1e8bafffeqBxkd3I0V5u1Gn","cost":0,"tokens":{"input":7967,"output":65,"reasoning":0,"cache":{"read":10112,"write":0}}}}

data: {"id":"evt_251e2842b001TEcU2koLDzhDzs","created":1796670129195,"type":"session.execution.succeeded","data":{"sessionID":"ses_dae1e8bafffeqBxkd3I0V5u1Gn"},"durable":{"aggregateID":"ses_dae1e8bafffeqBxkd3I0V5u1Gn","seq":20,"version":1}}

data: {"id":"evt_251e2ad99001rqbE2ROMuJnVYe","created":1796670139801,"type":"session.inbox.enqueued","location":{"directory":"/home/dev/demo"},"data":{"inboxID":"msg_251e2ad98001hmp05kkUUZlHj0","sessionID":"ses_dae1e8bafffeqBxkd3I0V5u1Gn","item":{"type":"user","payload":{"text":"Use your question tool to ask me (single choice) which CI to use: GitHub Actions or Buildkite. Then confirm in one sentence."},"delivery":"steer"}},"durable":{"aggregateID":"ses_dae1e8bafffeqBxkd3I0V5u1Gn","seq":21,"version":1}}

data: {"id":"evt_251e2ad9c001liqOIF4k73NtNI","created":1796670139804,"type":"session.execution.started","data":{"sessionID":"ses_dae1e8bafffeqBxkd3I0V5u1Gn"},"durable":{"aggregateID":"ses_dae1e8bafffeqBxkd3I0V5u1Gn","seq":22,"version":1}}

data: {"id":"evt_251e2ada4001KQEhSc9M5K0CNL","created":1796670139812,"type":"session.inbox.delivered","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae1e8bafffeqBxkd3I0V5u1Gn","inboxID":"msg_251e2ad98001hmp05kkUUZlHj0"},"durable":{"aggregateID":"ses_dae1e8bafffeqBxkd3I0V5u1Gn","seq":23,"version":1}}

data: {"id":"evt_251e2b1d7001zqjPde8Pq8mVMQ","created":1796670140887,"type":"session.step.started","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae1e8bafffeqBxkd3I0V5u1Gn","agent":"build","model":{"id":"deepseek-v4.1-flash-free","providerID":"opencode","variant":"default"},"assistantMessageID":"msg_251e2ada90013ALJmwqKzyGICT","snapshot":"5dadd1311caf60dbb1c640bf8060a87309319eee","started":1796670139821},"durable":{"aggregateID":"ses_dae1e8bafffeqBxkd3I0V5u1Gn","seq":24,"version":1}}

data: {"id":"evt_251e2b1d9001mpR1eXSU7kPPK1","created":1796670140889,"type":"session.step.first-token","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae1e8bafffeqBxkd3I0V5u1Gn","assistantMessageID":"msg_251e2ada90013ALJmwqKzyGICT"},"durable":{"aggregateID":"ses_dae1e8bafffeqBxkd3I0V5u1Gn","seq":25,"version":1}}

data: {"id":"evt_251e2b1db001vB2BKw8zPUOWeR","created":1796670140891,"type":"session.tool.input.started","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae1e8bafffeqBxkd3I0V5u1Gn","assistantMessageID":"msg_251e2ada90013ALJmwqKzyGICT","id":"call_cf77e5ea3ce84b6b9a1fc816","name":"question"},"durable":{"aggregateID":"ses_dae1e8bafffeqBxkd3I0V5u1Gn","seq":26,"version":1}}

data: {"id":"evt_251e2b5dc0010bk5Z3GU1rJ0p9","created":1796670141916,"type":"session.tool.input.ended","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae1e8bafffeqBxkd3I0V5u1Gn","assistantMessageID":"msg_251e2ada90013ALJmwqKzyGICT","id":"call_cf77e5ea3ce84b6b9a1fc816","text":"{\"questions\":[{\"question\":\"Which CI system do you want to use for this project?\",\"header\":\"CI choice\",\"options\":[{\"label\":\"GitHub Actions\",\"description\":\"Run CI with GitHub-hosted or self-hosted runners via workflows in .github/workflows.\"}…"},"durable":{"aggregateID":"ses_dae1e8bafffeqBxkd3I0V5u1Gn","seq":27,"version":1}}

data: {"id":"evt_251e2b5dd001ysNNWj5K5MRKYF","created":1796670141917,"type":"session.tool.called","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae1e8bafffeqBxkd3I0V5u1Gn","assistantMessageID":"msg_251e2ada90013ALJmwqKzyGICT","id":"call_cf77e5ea3ce84b6b9a1fc816","input":{"questions":[{"question":"Which CI system do you want to use for this project?","header":"CI choice","options":[{"label":"GitHub Actions","description":"Run CI with GitHub-hosted or self-hosted runners via workflows in .github/workflows."},{"label":"Buildkite","description":"Run CI with Buildkite pipelines and agents configured in buildkite/."}]}]},"executed":false},"durable":{"aggregateID":"ses_dae1e8bafffeqBxkd3I0V5u1Gn","seq":28,"version":1}}

data: {"id":"evt_251e2b5df001bjV9deZ1uSc5zp","created":1796670141919,"type":"session.step.streamed","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae1e8bafffeqBxkd3I0V5u1Gn","assistantMessageID":"msg_251e2ada90013ALJmwqKzyGICT"},"durable":{"aggregateID":"ses_dae1e8bafffeqBxkd3I0V5u1Gn","seq":29,"version":1}}

data: {"id":"evt_251e2b5e2002kp4vJls2gycQ5V","created":1796670141922,"type":"form.created","location":{"directory":"/home/dev/demo"},"data":{"form":{"id":"frm_251e2b5e2001cXxy4J0qaI5FXo","sessionID":"ses_dae1e8bafffeqBxkd3I0V5u1Gn","title":"Questions","metadata":{"kind":"question","tool":{"messageID":"msg_251e2ada90013ALJmwqKzyGICT","id":"call_cf77e5ea3ce84b6b9a1fc816"}},"fields":[{"key":"q0","title":"CI choice","description":"Which CI system do you want to use for this project?","type":"string","options":[{"value":"GitHub Actions","label":"GitHub Actions","description":"Run CI with GitHub-hosted or self-hosted runners via workflows in .github/workflows."},{"value":"Buildkite","label":"Buildkite","description":"Run CI with Buildkite pipelines and agents configured in buildkite/."}],"custom":true}]}}}

data: {"id":"evt_251e2b748001HF4rG6B4Fv5snU","created":1796670142280,"type":"form.replied","location":{"directory":"/home/dev/demo"},"data":{"id":"frm_251e2b5e2001cXxy4J0qaI5FXo","sessionID":"ses_dae1e8bafffeqBxkd3I0V5u1Gn","answer":{"q0":"Buildkite"}}}

data: {"id":"evt_251e2b7490011Jx4yAySPHjdqn","created":1796670142281,"type":"session.tool.success","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae1e8bafffeqBxkd3I0V5u1Gn","assistantMessageID":"msg_251e2ada90013ALJmwqKzyGICT","id":"call_cf77e5ea3ce84b6b9a1fc816","content":[{"type":"text","text":"User has answered your questions: \"Which CI system do you want to use for this project?\"=\"Buildkite\". You can now continue with the user's answers in mind."}],"metadata":{"answers":[["Buildkite"]],"truncated":false},"executed":false},"durable":{"aggregateID":"ses_dae1e8bafffeqBxkd3I0V5u1Gn","seq":30,"version":2}}

data: {"id":"evt_251e2b750001dgSwDpOwO62TKh","created":1796670142288,"type":"session.step.ended","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae1e8bafffeqBxkd3I0V5u1Gn","assistantMessageID":"msg_251e2ada90013ALJmwqKzyGICT","finish":"tool-calls","rawFinish":"tool_calls","tokens":{"input":164,"output":127,"reasoning":0,"cache":{"read":8960,"write":0}},"cost":0,"snapshot":"5dadd1311caf60dbb1c640bf8060a87309319eee","files":[]},"durable":{"aggregateID":"ses_dae1e8bafffeqBxkd3I0V5u1Gn","seq":31,"version":1}}

data: {"id":"evt_251e2b753001JXhm5FdrfxObss","created":1796670142291,"type":"session.usage.updated","data":{"sessionID":"ses_dae1e8bafffeqBxkd3I0V5u1Gn","cost":0,"tokens":{"input":8131,"output":192,"reasoning":0,"cache":{"read":19072,"write":0}}}}

data: {"id":"evt_251e2bc51001IlzzwjFY7s1V6S","created":1796670143569,"type":"session.step.started","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae1e8bafffeqBxkd3I0V5u1Gn","agent":"build","model":{"id":"deepseek-v4.1-flash-free","providerID":"opencode","variant":"default"},"assistantMessageID":"msg_251e2b75c001g59xEefC5jkkpa","snapshot":"5dadd1311caf60dbb1c640bf8060a87309319eee","started":1796670142305},"durable":{"aggregateID":"ses_dae1e8bafffeqBxkd3I0V5u1Gn","seq":32,"version":1}}

data: {"id":"evt_251e2bc53001v7igqOVhVfDH6k","created":1796670143571,"type":"session.step.first-token","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae1e8bafffeqBxkd3I0V5u1Gn","assistantMessageID":"msg_251e2b75c001g59xEefC5jkkpa"},"durable":{"aggregateID":"ses_dae1e8bafffeqBxkd3I0V5u1Gn","seq":33,"version":1}}

data: {"id":"evt_251e2bc54001bUCnZizCdxtiP1","created":1796670143572,"type":"session.text.started","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae1e8bafffeqBxkd3I0V5u1Gn","assistantMessageID":"msg_251e2b75c001g59xEefC5jkkpa","ordinal":0},"durable":{"aggregateID":"ses_dae1e8bafffeqBxkd3I0V5u1Gn","seq":34,"version":1}}

data: {"id":"evt_251e2bcb9001tBW9BJYVF4grIj","created":1796670143673,"type":"session.text.delta","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae1e8bafffeqBxkd3I0V5u1Gn","assistantMessageID":"msg_251e2b75c001g59xEefC5jkkpa","ordinal":0,"delta":"You chose Buildkite, so we'll set up the CI with Buildk"}}

data: {"id":"evt_251e2bcf1001z7KsnDtl68VJwT","created":1796670143729,"type":"session.text.delta","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae1e8bafffeqBxkd3I0V5u1Gn","assistantMessageID":"msg_251e2b75c001g59xEefC5jkkpa","ordinal":0,"delta":"ite pipelines."}}

data: {"id":"evt_251e2bcf10025mjCI6ViHQ5Cht","created":1796670143729,"type":"session.text.ended","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae1e8bafffeqBxkd3I0V5u1Gn","assistantMessageID":"msg_251e2b75c001g59xEefC5jkkpa","ordinal":0,"text":"You chose Buildkite, so we'll set up the CI with Buildkite pipelines."},"durable":{"aggregateID":"ses_dae1e8bafffeqBxkd3I0V5u1Gn","seq":35,"version":1}}

data: {"id":"evt_251e2bcf3001KTRt6oFUQSfAgn","created":1796670143731,"type":"session.step.streamed","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae1e8bafffeqBxkd3I0V5u1Gn","assistantMessageID":"msg_251e2b75c001g59xEefC5jkkpa"},"durable":{"aggregateID":"ses_dae1e8bafffeqBxkd3I0V5u1Gn","seq":36,"version":1}}

data: {"id":"evt_251e2bcf8001JjyVJMuf0oz27o","created":1796670143736,"type":"session.step.ended","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae1e8bafffeqBxkd3I0V5u1Gn","assistantMessageID":"msg_251e2b75c001g59xEefC5jkkpa","finish":"stop","rawFinish":"stop","tokens":{"input":209,"output":21,"reasoning":0,"cache":{"read":9088,"write":0}},"cost":0,"snapshot":"5dadd1311caf60dbb1c640bf8060a87309319eee","files":[]},"durable":{"aggregateID":"ses_dae1e8bafffeqBxkd3I0V5u1Gn","seq":37,"version":1}}

data: {"id":"evt_251e2bcf9001bf1HWGW0K8a2Ah","created":1796670143737,"type":"session.usage.updated","data":{"sessionID":"ses_dae1e8bafffeqBxkd3I0V5u1Gn","cost":0,"tokens":{"input":8340,"output":213,"reasoning":0,"cache":{"read":28160,"write":0}}}}

data: {"id":"evt_251e2bcfc001NWg3SMmAlnqHLP","created":1796670143740,"type":"session.execution.succeeded","data":{"sessionID":"ses_dae1e8bafffeqBxkd3I0V5u1Gn"},"durable":{"aggregateID":"ses_dae1e8bafffeqBxkd3I0V5u1Gn","seq":38,"version":1}}

data: {"id":"evt_251e2e0c1001k2vg51DfTy1fp1","created":1796670152897,"type":"session.inbox.enqueued","location":{"directory":"/home/dev/demo"},"data":{"inboxID":"msg_251e2e0bf001p6pgwqgrnJzJVD","sessionID":"ses_dae1e8bafffeqBxkd3I0V5u1Gn","item":{"type":"user","payload":{"text":"Use your question tool to ask me which license to use: MIT or Apache-2.0."},"delivery":"steer"}},"durable":{"aggregateID":"ses_dae1e8bafffeqBxkd3I0V5u1Gn","seq":39,"version":1}}

data: {"id":"evt_251e2e0c3001GxNftpTcD7ghvj","created":1796670152899,"type":"session.execution.started","data":{"sessionID":"ses_dae1e8bafffeqBxkd3I0V5u1Gn"},"durable":{"aggregateID":"ses_dae1e8bafffeqBxkd3I0V5u1Gn","seq":40,"version":1}}

data: {"id":"evt_251e2e0c9001r57Lb8YjE2lwW3","created":1796670152905,"type":"session.inbox.delivered","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae1e8bafffeqBxkd3I0V5u1Gn","inboxID":"msg_251e2e0bf001p6pgwqgrnJzJVD"},"durable":{"aggregateID":"ses_dae1e8bafffeqBxkd3I0V5u1Gn","seq":41,"version":1}}

data: {"id":"evt_251e2e494001X21t2BUuP1QGZh","created":1796670153876,"type":"session.step.started","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae1e8bafffeqBxkd3I0V5u1Gn","agent":"build","model":{"id":"deepseek-v4.1-flash-free","providerID":"opencode","variant":"default"},"assistantMessageID":"msg_251e2e0ce001S7cLQJ70UOgxd2","snapshot":"5dadd1311caf60dbb1c640bf8060a87309319eee","started":1796670152914},"durable":{"aggregateID":"ses_dae1e8bafffeqBxkd3I0V5u1Gn","seq":42,"version":1}}

data: {"id":"evt_251e2e496001bGV3GKOuU71gx6","created":1796670153878,"type":"session.step.first-token","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae1e8bafffeqBxkd3I0V5u1Gn","assistantMessageID":"msg_251e2e0ce001S7cLQJ70UOgxd2"},"durable":{"aggregateID":"ses_dae1e8bafffeqBxkd3I0V5u1Gn","seq":43,"version":1}}

data: {"id":"evt_251e2e497001MGR0278H42662e","created":1796670153879,"type":"session.tool.input.started","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae1e8bafffeqBxkd3I0V5u1Gn","assistantMessageID":"msg_251e2e0ce001S7cLQJ70UOgxd2","id":"call_0c1198805d52468fbd108bdf","name":"question"},"durable":{"aggregateID":"ses_dae1e8bafffeqBxkd3I0V5u1Gn","seq":44,"version":1}}

data: {"id":"evt_251e2e86d001TnZoB9iK7GkhoZ","created":1796670154861,"type":"session.tool.input.ended","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae1e8bafffeqBxkd3I0V5u1Gn","assistantMessageID":"msg_251e2e0ce001S7cLQJ70UOgxd2","id":"call_0c1198805d52468fbd108bdf","text":"{\"questions\":[{\"header\":\"License\",\"options\":[{\"description\":\"Permissive, short, and the most common choice for small open-source projects.\",\"label\":\"MIT\"},{\"description\":\"Permissive with an explicit patent grant and more detailed terms.\",\"l…"},"durable":{"aggregateID":"ses_dae1e8bafffeqBxkd3I0V5u1Gn","seq":45,"version":1}}

data: {"id":"evt_251e2e86e001tvHj54RuGv2p6E","created":1796670154862,"type":"session.tool.called","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae1e8bafffeqBxkd3I0V5u1Gn","assistantMessageID":"msg_251e2e0ce001S7cLQJ70UOgxd2","id":"call_0c1198805d52468fbd108bdf","input":{"questions":[{"header":"License","options":[{"description":"Permissive, short, and the most common choice for small open-source projects.","label":"MIT"},{"description":"Permissive with an explicit patent grant and more detailed terms.","label":"Apache-2.0"}],"question":"Which license should this project use?"}]},"executed":false},"durable":{"aggregateID":"ses_dae1e8bafffeqBxkd3I0V5u1Gn","seq":46,"version":1}}

data: {"id":"evt_251e2e870001kVD2gV7lezMHt3","created":1796670154864,"type":"session.step.streamed","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae1e8bafffeqBxkd3I0V5u1Gn","assistantMessageID":"msg_251e2e0ce001S7cLQJ70UOgxd2"},"durable":{"aggregateID":"ses_dae1e8bafffeqBxkd3I0V5u1Gn","seq":47,"version":1}}

data: {"id":"evt_251e2e871002iY2gk8TvO1FszQ","created":1796670154865,"type":"form.created","location":{"directory":"/home/dev/demo"},"data":{"form":{"id":"frm_251e2e8710012yHrDE5gx4qySL","sessionID":"ses_dae1e8bafffeqBxkd3I0V5u1Gn","title":"Questions","metadata":{"kind":"question","tool":{"messageID":"msg_251e2e0ce001S7cLQJ70UOgxd2","id":"call_0c1198805d52468fbd108bdf"}},"fields":[{"key":"q0","title":"License","description":"Which license should this project use?","type":"string","options":[{"value":"MIT","label":"MIT","description":"Permissive, short, and the most common choice for small open-source projects."},{"value":"Apache-2.0","label":"Apache-2.0","description":"Permissive with an explicit patent grant and more detailed terms."}],"custom":true}]}}}

data: {"id":"evt_251e2e9ed001nwR6Xe7i2BX8QK","created":1796670155245,"type":"form.cancelled","location":{"directory":"/home/dev/demo"},"data":{"id":"frm_251e2e8710012yHrDE5gx4qySL","sessionID":"ses_dae1e8bafffeqBxkd3I0V5u1Gn"}}

data: {"id":"evt_251e2e9ee001tbEf6EhlkFQEsv","created":1796670155246,"type":"session.tool.failed","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae1e8bafffeqBxkd3I0V5u1Gn","assistantMessageID":"msg_251e2e0ce001S7cLQJ70UOgxd2","id":"call_0c1198805d52468fbd108bdf","error":{"type":"aborted","message":"The user dismissed this question"},"executed":false},"durable":{"aggregateID":"ses_dae1e8bafffeqBxkd3I0V5u1Gn","seq":48,"version":2}}

data: {"id":"evt_251e2e9f6001SAR15GDOknb7Y1","created":1796670155254,"type":"session.step.failed","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae1e8bafffeqBxkd3I0V5u1Gn","assistantMessageID":"msg_251e2e0ce001S7cLQJ70UOgxd2","error":{"type":"aborted","message":"Step interrupted"},"rawFinish":"tool_calls","tokens":{"input":125,"output":115,"reasoning":0,"cache":{"read":9216,"write":0}},"cost":0,"snapshot":"5dadd1311caf60dbb1c640bf8060a87309319eee","files":[]},"durable":{"aggregateID":"ses_dae1e8bafffeqBxkd3I0V5u1Gn","seq":49,"version":1}}

data: {"id":"evt_251e2e9f7001xBzi9Uhajf2RKD","created":1796670155255,"type":"session.usage.updated","data":{"sessionID":"ses_dae1e8bafffeqBxkd3I0V5u1Gn","cost":0,"tokens":{"input":8465,"output":328,"reasoning":0,"cache":{"read":37376,"write":0}}}}

data: {"id":"evt_251e2e9f8001G29CYowSJlAzAW","created":1796670155256,"type":"session.execution.interrupted","data":{"sessionID":"ses_dae1e8bafffeqBxkd3I0V5u1Gn","reason":"user"},"durable":{"aggregateID":"ses_dae1e8bafffeqBxkd3I0V5u1Gn","seq":50,"version":1}}

data: {"id":"evt_251e3016a001UMq4uIEoSCgrCr","created":1796670161258,"type":"session.permissions","data":{"sessionID":"ses_dae1e8bafffeqBxkd3I0V5u1Gn","permissions":[]},"durable":{"aggregateID":"ses_dae1e8bafffeqBxkd3I0V5u1Gn","seq":51,"version":1}}

data: {"id":"evt_251e301da002mcXmsXOkXd3gJk","created":1796670161370,"type":"session.inbox.enqueued","location":{"directory":"/home/dev/demo"},"data":{"inboxID":"msg_251e301da001P12xX9KEyofI2t","sessionID":"ses_dae1e8bafffeqBxkd3I0V5u1Gn","item":{"type":"user","payload":{"text":"Run `sleep 30` with the shell tool, then say finished."},"delivery":"steer"}},"durable":{"aggregateID":"ses_dae1e8bafffeqBxkd3I0V5u1Gn","seq":52,"version":1}}

data: {"id":"evt_251e301dc0018AJLtGaZpHxxgy","created":1796670161372,"type":"session.execution.started","data":{"sessionID":"ses_dae1e8bafffeqBxkd3I0V5u1Gn"},"durable":{"aggregateID":"ses_dae1e8bafffeqBxkd3I0V5u1Gn","seq":53,"version":1}}

data: {"id":"evt_251e301e100141ptLAQvzCAOru","created":1796670161377,"type":"session.inbox.delivered","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae1e8bafffeqBxkd3I0V5u1Gn","inboxID":"msg_251e301da001P12xX9KEyofI2t"},"durable":{"aggregateID":"ses_dae1e8bafffeqBxkd3I0V5u1Gn","seq":54,"version":1}}

data: {"id":"evt_251e306a30010U3OHI2rQsrtKM","created":1796670162595,"type":"session.step.started","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae1e8bafffeqBxkd3I0V5u1Gn","agent":"build","model":{"id":"deepseek-v4.1-flash-free","providerID":"opencode","variant":"default"},"assistantMessageID":"msg_251e301e4001AxZnr75sSb7aAz","snapshot":"5dadd1311caf60dbb1c640bf8060a87309319eee","started":1796670161383},"durable":{"aggregateID":"ses_dae1e8bafffeqBxkd3I0V5u1Gn","seq":55,"version":1}}

data: {"id":"evt_251e306a5001AdD4J0bLszAo4i","created":1796670162597,"type":"session.step.first-token","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae1e8bafffeqBxkd3I0V5u1Gn","assistantMessageID":"msg_251e301e4001AxZnr75sSb7aAz"},"durable":{"aggregateID":"ses_dae1e8bafffeqBxkd3I0V5u1Gn","seq":56,"version":1}}

data: {"id":"evt_251e306a6001aoGfZb220NfaYG","created":1796670162598,"type":"session.reasoning.started","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae1e8bafffeqBxkd3I0V5u1Gn","assistantMessageID":"msg_251e301e4001AxZnr75sSb7aAz","ordinal":0,"native":{"reasoningField":"reasoning_content"}},"durable":{"aggregateID":"ses_dae1e8bafffeqBxkd3I0V5u1Gn","seq":57,"version":1}}

data: {"id":"evt_251e3070b0016JH8szYnCQE8T1","created":1796670162699,"type":"session.reasoning.delta","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae1e8bafffeqBxkd3I0V5u1Gn","assistantMessageID":"msg_251e301e4001AxZnr75sSb7aAz","ordinal":0,"delta":"The user wants me to run sleep 30. Note the timeout default 120000 ms so"}}

data: {"id":"evt_251e3077a001r4XsmY7aP3PmSc","created":1796670162810,"type":"session.reasoning.delta","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae1e8bafffeqBxkd3I0V5u1Gn","assistantMessageID":"msg_251e301e4001AxZnr75sSb7aAz","ordinal":0,"delta":" 30s is fine.\n\nBut wait — is there a reason"}}

data: {"id":"evt_251e307f0001Eb9Fnf3L35ADRd","created":1796670162928,"type":"session.reasoning.delta","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae1e8bafffeqBxkd3I0V5u1Gn","assistantMessageID":"msg_251e301e4001AxZnr75sSb7aAz","ordinal":0,"delta":" to use automation instead? No, just do"}}

data: {"id":"evt_251e30858001ahFtV3zFALNDZy","created":1796670163032,"type":"session.reasoning.delta","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae1e8bafffeqBxkd3I0V5u1Gn","assistantMessageID":"msg_251e301e4001AxZnr75sSb7aAz","ordinal":0,"delta":" it.\n\nHmm, actually there's a consideration: the previous question was dismissed. But the"}}

data: {"id":"evt_251e308d3001BucWJyf6CF4dDl","created":1796670163155,"type":"session.reasoning.delta","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae1e8bafffeqBxkd3I0V5u1Gn","assistantMessageID":"msg_251e301e4001AxZnr75sSb7aAz","ordinal":0,"delta":" user now asks a new task. Just do"}}

data: {"id":"evt_251e309220015O8vX9RDx3Rc20","created":1796670163234,"type":"session.reasoning.delta","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae1e8bafffeqBxkd3I0V5u1Gn","assistantMessageID":"msg_251e301e4001AxZnr75sSb7aAz","ordinal":0,"delta":" it."}}

data: {"id":"evt_251e30922002TXcfDLtqhJRyz6","created":1796670163234,"type":"session.tool.input.started","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae1e8bafffeqBxkd3I0V5u1Gn","assistantMessageID":"msg_251e301e4001AxZnr75sSb7aAz","id":"call_78d0d64a7d29407887323404","name":"shell"},"durable":{"aggregateID":"ses_dae1e8bafffeqBxkd3I0V5u1Gn","seq":58,"version":1}}

data: {"id":"evt_251e309e3001HRO3kQ4I3D51t7","created":1796670163427,"type":"session.reasoning.ended","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae1e8bafffeqBxkd3I0V5u1Gn","assistantMessageID":"msg_251e301e4001AxZnr75sSb7aAz","ordinal":0,"text":"The user wants me to run sleep 30. Note the timeout default 120000 ms so 30s is fine.\n\nBut wait — is there a reason to use automation instead? No, just do it.\n\nHmm, actually there's a consideration: the previous question was dismissed. But …","native":{"reasoningField":"reasoning_content"}},"durable":{"aggregateID":"ses_dae1e8bafffeqBxkd3I0V5u1Gn","seq":59,"version":1}}

data: {"id":"evt_251e309e40018s75dpjJZKQ3cH","created":1796670163428,"type":"session.tool.input.ended","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae1e8bafffeqBxkd3I0V5u1Gn","assistantMessageID":"msg_251e301e4001AxZnr75sSb7aAz","id":"call_78d0d64a7d29407887323404","text":"{\"command\":\"sleep 30\"}"},"durable":{"aggregateID":"ses_dae1e8bafffeqBxkd3I0V5u1Gn","seq":60,"version":1}}

data: {"id":"evt_251e309e50013PSAoWbtVWEL75","created":1796670163429,"type":"session.tool.called","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae1e8bafffeqBxkd3I0V5u1Gn","assistantMessageID":"msg_251e301e4001AxZnr75sSb7aAz","id":"call_78d0d64a7d29407887323404","input":{"command":"sleep 30"},"executed":false},"durable":{"aggregateID":"ses_dae1e8bafffeqBxkd3I0V5u1Gn","seq":61,"version":1}}

data: {"id":"evt_251e309e6001ASIuqF96M8sZTp","created":1796670163430,"type":"session.step.streamed","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae1e8bafffeqBxkd3I0V5u1Gn","assistantMessageID":"msg_251e301e4001AxZnr75sSb7aAz"},"durable":{"aggregateID":"ses_dae1e8bafffeqBxkd3I0V5u1Gn","seq":62,"version":1}}

data: {"id":"evt_251e309eb0019pyPH7EyzAykDP","created":1796670163435,"type":"shell.created","location":{"directory":"/home/dev/demo"},"data":{"info":{"id":"sh_251e309e80019krylAJ0V0tLZP","status":"running","command":"sleep 30","cwd":"/home/dev/demo","shell":"/usr/bin/bash","file":"/home/dev/oc/data/opencode/shell/d83ecffe50f33523d8b601cdf9c84aa357f16023/sh_251e309e80019krylAJ0V0tLZP.out","metadata":{"sessionID":"ses_dae1e8bafffeqBxkd3I0V5u1Gn","callID":"call_78d0d64a7d29407887323404"},"time":{"started":1796670163434},"pid":511094}}}

data: {"id":"evt_251e309ec001lceuM9NSlUB7aE","created":1796670163436,"type":"session.tool.progress","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae1e8bafffeqBxkd3I0V5u1Gn","assistantMessageID":"msg_251e301e4001AxZnr75sSb7aAz","id":"call_78d0d64a7d29407887323404","metadata":{"shellID":"sh_251e309e80019krylAJ0V0tLZP"}}}

data: {"id":"evt_251e32578001kFpOS0r3NUfjX4","created":1796670170488,"type":"session.inbox.enqueued","location":{"directory":"/home/dev/demo"},"data":{"inboxID":"msg_251e32577001HIC4Gr0kwpwfA8","sessionID":"ses_dae1e8bafffeqBxkd3I0V5u1Gn","item":{"type":"user","payload":{"text":"Afterwards say banana."},"delivery":"queue"}},"durable":{"aggregateID":"ses_dae1e8bafffeqBxkd3I0V5u1Gn","seq":63,"version":1}}

data: {"id":"evt_251e32a46001HQld5AEjLC4HF2","created":1796670171718,"type":"shell.exited","location":{"directory":"/home/dev/demo"},"data":{"id":"sh_251e309e80019krylAJ0V0tLZP","status":"killed"}}

data: {"id":"evt_251e32a46002XBh75rC14zi6tn","created":1796670171718,"type":"experimental.job.updated","location":{"directory":"/home/dev/demo"},"data":{"info":{"kind":"shell","id":"sh_251e309e80019krylAJ0V0tLZP","sessionID":"ses_dae1e8bafffeqBxkd3I0V5u1Gn","status":"completed","title":"sleep 30","time":{"started":1796670163436,"completed":1796670171718},"shellID":"sh_251e309e80019krylAJ0V0tLZP","command":"sleep 30"}}}

data: {"id":"evt_251e32a470012PgzTTLXF45BBN","created":1796670171719,"type":"session.tool.failed","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae1e8bafffeqBxkd3I0V5u1Gn","assistantMessageID":"msg_251e301e4001AxZnr75sSb7aAz","id":"call_78d0d64a7d29407887323404","error":{"type":"tool.execution","message":"[no output; output file: /home/dev/oc/data/opencode/shell/d83ecffe50f33523d8b601cdf9c84aa357f16023/sh_251e309e80019krylAJ0V0tLZP.out]\n\nCommand interrupted by the user (shell ID: sh_251e309e80019krylAJ0V0tLZP)."},"metadata":{"shellID":"sh_251e309e80019krylAJ0V0tLZP","interrupted":true,"truncated":false,"notice":"[no output; output file: /home/dev/oc/data/opencode/shell/d83ecffe50f33523d8b601cdf9c84aa357f16023/sh_251e309e80019krylAJ0V0tLZP.out]\n\nCommand interrupted by the user (shell ID: sh_251e309e80019krylAJ0V0tLZP)."},"executed":false},"durable":{"aggregateID":"ses_dae1e8bafffeqBxkd3I0V5u1Gn","seq":64,"version":2}}

data: {"id":"evt_251e32a4d001pgPv2l8e5oetxX","created":1796670171725,"type":"session.step.failed","location":{"directory":"/home/dev/demo"},"data":{"sessionID":"ses_dae1e8bafffeqBxkd3I0V5u1Gn","assistantMessageID":"msg_251e301e4001AxZnr75sSb7aAz","error":{"type":"aborted","message":"Step interrupted"},"rawFinish":"tool_calls","tokens":{"input":286,"output":40,"reasoning":71,"cache":{"read":9216,"write":0}},"cost":0,"snapshot":"5dadd1311caf60dbb1c640bf8060a87309319eee","files":[]},"durable":{"aggregateID":"ses_dae1e8bafffeqBxkd3I0V5u1Gn","seq":65,"version":1}}

data: {"id":"evt_251e32a4e001vIzrIWaPqgztsT","created":1796670171726,"type":"session.usage.updated","data":{"sessionID":"ses_dae1e8bafffeqBxkd3I0V5u1Gn","cost":0,"tokens":{"input":8751,"output":368,"reasoning":71,"cache":{"read":46592,"write":0}}}}

data: {"id":"evt_251e32a4f001LopA7Zq2zz6umR","created":1796670171727,"type":"session.execution.interrupted","data":{"sessionID":"ses_dae1e8bafffeqBxkd3I0V5u1Gn","reason":"user"},"durable":{"aggregateID":"ses_dae1e8bafffeqBxkd3I0V5u1Gn","seq":66,"version":1}}


"""#
}
