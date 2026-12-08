// Real hook payloads, captured from Claude Code 2.1.337 and Codex 0.174.0
// runs in a scratch project (paths and ids anonymised, otherwise verbatim).
// The transcript is a slice of a real Claude Code session transcript.
// The OpenCode ones are what Glance's plugin handed to `glancectl hook
// opencode` inside a real OpenCode 2.4.5 server, driven by a local stub
// model (a tool call that needs permission, a question, a provider error).

enum AgentFixtures {
    static let claudeSessionStart = #"""
{"session_id":"3941efda-7d00-4aa4-b64e-a6273f62f479","transcript_path":"/home/dev/.claude/projects/-home-dev-proj/3941efda-7d00-4aa4-b64e-a6273f62f479.jsonl","cwd":"/home/dev/proj","hook_event_name":"SessionStart","source":"startup"}
"""#

    static let claudePromptSubmit = #"""
{"session_id":"e7116508-b2bd-4138-a103-4686d1afcfc6","transcript_path":"/home/dev/.claude/projects/-home-dev-proj/e7116508-b2bd-4138-a103-4686d1afcfc6.jsonl","cwd":"/home/dev/proj","scratchpad_dir":"/tmp/dev-scratch","prompt_id":"f603b417-5d5c-4975-980a-738f4fa1b817","permission_mode":"default","hook_event_name":"UserPromptSubmit","prompt":"Use the AskUserQuestion tool to ask me which color I like: red or blue. Then say the answer."}
"""#

    static let claudePreToolUse = #"""
{"session_id":"e7116508-b2bd-4138-a103-4686d1afcfc6","transcript_path":"/home/dev/.claude/projects/-home-dev-proj/e7116508-b2bd-4138-a103-4686d1afcfc6.jsonl","cwd":"/home/dev/proj","scratchpad_dir":"/tmp/dev-scratch","prompt_id":"f603b417-5d5c-4975-980a-738f4fa1b817","permission_mode":"default","effort":{"level":"medium"},"hook_event_name":"PreToolUse","tool_name":"AskUserQuestion","tool_input":{"questions":[{"question":"Which color do you like: red or blue?","header":"Color","options":[{"label":"Red","description":"Choose red as your favorite color."},{"label":"Blue","description":"Choose blue as your favorite color."}],"multiSelect":false}]},"tool_use_id":"toolu_01EzfbmeHHvHTfiuy9ALEFWN"}
"""#

    static let claudePermissionBash = #"""
{"session_id":"d1260f41-9227-4c68-b3fd-038e662f23ee","transcript_path":"/home/dev/.claude/projects/-home-dev-proj/d1260f41-9227-4c68-b3fd-038e662f23ee.jsonl","cwd":"/home/dev/proj","scratchpad_dir":"/tmp/dev-scratch","prompt_id":"29cf826d-1394-469f-8511-fc8637cdabfc","permission_mode":"default","effort":{"level":"medium"},"hook_event_name":"PermissionRequest","tool_name":"Bash","tool_input":{"command":"echo hi > out.txt","description":"Write 'hi' into out.txt"},"permission_suggestions":[{"type":"addDirectories","directories":["/home/dev/proj"],"destination":"session"}]}
"""#

    static let claudePermissionQuestion = #"""
{"session_id":"e7116508-b2bd-4138-a103-4686d1afcfc6","transcript_path":"/home/dev/.claude/projects/-home-dev-proj/e7116508-b2bd-4138-a103-4686d1afcfc6.jsonl","cwd":"/home/dev/proj","scratchpad_dir":"/tmp/dev-scratch","prompt_id":"f603b417-5d5c-4975-980a-738f4fa1b817","permission_mode":"default","effort":{"level":"medium"},"hook_event_name":"PermissionRequest","tool_name":"AskUserQuestion","tool_input":{"questions":[{"question":"Which color do you like: red or blue?","header":"Color","options":[{"label":"Red","description":"Choose red as your favorite color."},{"label":"Blue","description":"Choose blue as your favorite color."}],"multiSelect":false}]}}
"""#

    static let claudeNotification = #"""
{"session_id":"e7116508-b2bd-4138-a103-4686d1afcfc6","transcript_path":"/home/dev/.claude/projects/-home-dev-proj/e7116508-b2bd-4138-a103-4686d1afcfc6.jsonl","cwd":"/home/dev/proj","scratchpad_dir":"/tmp/dev-scratch","prompt_id":"f603b417-5d5c-4975-980a-738f4fa1b817","hook_event_name":"Notification","message":"Claude needs your permission","notification_type":"permission_prompt"}
"""#

    static let claudePostToolUseQuestion = #"""
{"session_id":"e7116508-b2bd-4138-a103-4686d1afcfc6","transcript_path":"/home/dev/.claude/projects/-home-dev-proj/e7116508-b2bd-4138-a103-4686d1afcfc6.jsonl","cwd":"/home/dev/proj","scratchpad_dir":"/tmp/dev-scratch","prompt_id":"f603b417-5d5c-4975-980a-738f4fa1b817","permission_mode":"default","effort":{"level":"medium"},"hook_event_name":"PostToolUse","tool_name":"AskUserQuestion","tool_input":{"questions":[{"question":"Which color do you like: red or blue?","header":"Color","options":[{"label":"Red","description":"Choose red as your favorite color."},{"label":"Blue","description":"Choose blue as your favorite color."}],"multiSelect":false}],"answers":{"Which color do you like: red or blue?":"Blue"},"annotations":{}},"tool_response":{"questions":[{"question":"Which color do you like: red or blue?","header":"Color","options":[{"label":"Red","description":"Choose red as your favorite color."},{"label":"Blue","description":"Choose blue as your favorite color."}],"multiSelect":false}],"answers":{"Which color do you like: red or blue?":"Blue"},"annotations":{}},"tool_use_id":"toolu_01EzfbmeHHvHTfiuy9ALEFWN","duration_ms":1}
"""#

    static let claudeStop = #"""
{"session_id":"e7116508-b2bd-4138-a103-4686d1afcfc6","transcript_path":"/home/dev/.claude/projects/-home-dev-proj/e7116508-b2bd-4138-a103-4686d1afcfc6.jsonl","cwd":"/home/dev/proj","scratchpad_dir":"/tmp/dev-scratch","prompt_id":"f603b417-5d5c-4975-980a-738f4fa1b817","permission_mode":"default","effort":{"level":"medium"},"hook_event_name":"Stop","stop_hook_active":false,"last_assistant_message":"You picked blue.","background_tasks":[],"session_crons":[]}
"""#

    static let claudeSubagentStop = #"""
{"session_id":"e7116508-b2bd-4138-a103-4686d1afcfc6","transcript_path":"/home/dev/.claude/projects/-home-dev-proj/e7116508-b2bd-4138-a103-4686d1afcfc6.jsonl","cwd":"/home/dev/proj","scratchpad_dir":"/tmp/dev-scratch","prompt_id":"f603b417-5d5c-4975-980a-738f4fa1b817","permission_mode":"default","agent_id":"aa5248fa110242a06","agent_type":"","effort":{"level":"medium"},"hook_event_name":"SubagentStop","stop_hook_active":false,"agent_transcript_path":"/home/dev/.claude/projects/-home-dev-proj/e7116508-b2bd-4138-a103-4686d1afcfc6/subagents/agent-aa5248fa110242a06.jsonl","background_tasks":[],"session_crons":[]}
"""#

    static let claudeSessionEnd = #"""
{"session_id":"e7116508-b2bd-4138-a103-4686d1afcfc6","transcript_path":"/home/dev/.claude/projects/-home-dev-proj/e7116508-b2bd-4138-a103-4686d1afcfc6.jsonl","cwd":"/home/dev/proj","scratchpad_dir":"/tmp/dev-scratch","prompt_id":"f603b417-5d5c-4975-980a-738f4fa1b817","hook_event_name":"SessionEnd","reason":"other"}
"""#

    static let codexSessionStart = #"""
{"session_id":"01a252f8-601c-7403-a53b-eade6f9faf0a","transcript_path":"/home/dev/.codex/sessions/2026/12/08/rollout-2026-12-08T01-05-39-01a252f8-601c-7403-a53b-eade6f9faf0a.jsonl","cwd":"/home/dev/cproj","hook_event_name":"SessionStart","model":"gpt-6-luna","permission_mode":"default","source":"startup"}
"""#

    static let codexPromptSubmit = #"""
{"session_id":"01a252f8-601c-7403-a53b-eade6f9faf0a","turn_id":"01a252f8-63b7-7663-a839-6a373dfa3638","transcript_path":"/home/dev/.codex/sessions/2026/12/08/rollout-2026-12-08T01-05-39-01a252f8-601c-7403-a53b-eade6f9faf0a.jsonl","cwd":"/home/dev/cproj","hook_event_name":"UserPromptSubmit","model":"gpt-6-luna","permission_mode":"default","prompt":"Run ls and say how many files there are. Be brief."}
"""#

    static let codexPreToolUse = #"""
{"session_id":"01a252f8-601c-7403-a53b-eade6f9faf0a","turn_id":"01a252f8-63b7-7663-a839-6a373dfa3638","transcript_path":"/home/dev/.codex/sessions/2026/12/08/rollout-2026-12-08T01-05-39-01a252f8-601c-7403-a53b-eade6f9faf0a.jsonl","cwd":"/home/dev/cproj","hook_event_name":"PreToolUse","model":"gpt-6-luna","permission_mode":"default","tool_name":"Bash","tool_input":{"command":"ls"},"tool_use_id":"exec-25537c16-d06c-4949-918a-d7cc725423e3"}
"""#

    static let codexPermission = #"""
{"session_id":"01a252f8-e36d-7c30-a048-57656510634d","turn_id":"01a252f8-e657-73b3-81e6-e4a662ffb0d8","transcript_path":"/home/dev/.codex/sessions/2026/12/08/rollout-2026-12-08T01-06-12-01a252f8-e36d-7c30-a048-57656510634d.jsonl","cwd":"/home/dev/cproj","hook_event_name":"PermissionRequest","model":"gpt-6-luna","permission_mode":"default","tool_name":"Bash","tool_input":{"command":"touch made.txt","description":"May I create made.txt in the current workspace with touch made.txt?"}}
"""#

    static let codexPostToolUse = #"""
{"session_id":"01a252f8-601c-7403-a53b-eade6f9faf0a","turn_id":"01a252f8-63b7-7663-a839-6a373dfa3638","transcript_path":"/home/dev/.codex/sessions/2026/12/08/rollout-2026-12-08T01-05-39-01a252f8-601c-7403-a53b-eade6f9faf0a.jsonl","cwd":"/home/dev/cproj","hook_event_name":"PostToolUse","model":"gpt-6-luna","permission_mode":"default","tool_name":"Bash","tool_input":{"command":"ls"},"tool_response":"notes.txt\n","tool_use_id":"exec-25537c16-d06c-4949-918a-d7cc725423e3"}
"""#

    static let codexPostModelRequest = #"""
{"kind":"sampling","request_id":"2d1d5e02-8510-4c92-9bd0-3e9cacb98a80","attempt_number":1,"session_id":"01a252f8-601c-7403-a53b-eade6f9faf0a","thread_id":"01a252f8-601c-7403-a53b-eade6f9faf0a","turn_id":"01a252f8-63b7-7663-a839-6a373dfa3638","cwd":"/home/dev/cproj","transcript_path":"/home/dev/.codex/sessions/2026/12/08/rollout-2026-12-08T01-05-39-01a252f8-601c-7403-a53b-eade6f9faf0a.jsonl","model":"gpt-6-luna","hook_event_name":"PostModelRequest","status":"completed","error":null,"token_usage":{"input_tokens":15005,"cached_input_tokens":11392,"cache_write_input_tokens":0,"output_tokens":33,"reasoning_output_tokens":0,"total_tokens":15038},"response_id":"resp_04baffdd8cf60262016b1749d5420087d2831d2bbcfa7b412c"}
"""#

    static let codexStop = #"""
{"session_id":"01a252f8-601c-7403-a53b-eade6f9faf0a","turn_id":"01a252f8-63b7-7663-a839-6a373dfa3638","transcript_path":"/home/dev/.codex/sessions/2026/12/08/rollout-2026-12-08T01-05-39-01a252f8-601c-7403-a53b-eade6f9faf0a.jsonl","cwd":"/home/dev/cproj","hook_event_name":"Stop","model":"gpt-6-luna","permission_mode":"default","stop_hook_active":false,"last_assistant_message":"There is 1 file."}
"""#

    static let codexSessionEnd = #"""
{"session_id":"01a252f8-601c-7403-a53b-eade6f9faf0a","transcript_path":"/home/dev/.codex/sessions/2026/12/08/rollout-2026-12-08T01-05-39-01a252f8-601c-7403-a53b-eade6f9faf0a.jsonl","cwd":"/home/dev/cproj","hook_event_name":"SessionEnd","reason":"other"}
"""#

    static let claudeTranscript = #"""
{"type":"ai-title","aiTitle":"Notes.txt and out.txt write","sessionId":"d1260f41-9227-4c68-b3fd-038e662f23ee"}
{"type":"user","isSidechain":false,"uuid":"a30e4e48-0a53-483e-ab29-6a53241e8a3d","timestamp":"2026-12-07T23:36:00.307Z","message":{"role":"user","content":"Read notes.txt, then run the shell command 'echo hi > out.txt'. Reply in one short sentence."},"sessionId":"d1260f41-9227-4c68-b3fd-038e662f23ee"}
{"type":"ai-title","aiTitle":"Notes.txt and out.txt write","sessionId":"d1260f41-9227-4c68-b3fd-038e662f23ee"}
{"type":"assistant","isSidechain":false,"uuid":"8253f84d-7c88-4ec2-bbd5-c9bf169f8646","timestamp":"2026-12-07T23:36:01.650Z","message":{"id":"msg_011ChoF4HAJ9wQF7R79wseuh","model":"claude-haiku-5-5","role":"assistant","content":[{"type":"tool_use","id":"toolu_019LE8MZYoDPvxdcMVB8fDGR","name":"Bash","input":{"command":"cat notes.txt","description":"Read notes.txt in the working directory"},"caller":{"type":"direct"}}],"usage":{"input_tokens":2,"cache_creation_input_tokens":16155,"cache_read_input_tokens":24215,"output_tokens":169,"output_tokens_details":{"thinking_tokens":0},"server_tool_use":{"web_search_requests":0,"web_fetch_requests":0},"service_tier":"standard","cache_creation":{"ephemeral_1h_input_tokens":16155,"ephemeral_5m_input_tokens":0},"inference_geo":"global","iterations":[{"input_tokens":2,"output_tokens":169,"cache_read_input_tokens":24215,"cache_creation_input_tokens":16155,"cache_creation":{"ephemeral_5m_input_tokens":0,"ephemeral_1h_input_tokens":16155},"type":"message"}],"speed":"standard","fallback_credit":null}},"sessionId":"d1260f41-9227-4c68-b3fd-038e662f23ee"}
{"type":"assistant","isSidechain":false,"uuid":"9aac48dd-99ff-47a7-947e-eacbaf270ea3","timestamp":"2026-12-07T23:36:01.863Z","message":{"id":"msg_011ChoF4HAJ9wQF7R79wseuh","model":"claude-haiku-5-5","role":"assistant","content":[{"type":"tool_use","id":"toolu_01TgRntsu6WxerxizLbKwSZ2","name":"Bash","input":{"command":"echo hi > out.txt","description":"Write 'hi' into out.txt"},"caller":{"type":"direct"}}],"usage":{"input_tokens":2,"cache_creation_input_tokens":16155,"cache_read_input_tokens":24215,"output_tokens":169,"output_tokens_details":{"thinking_tokens":0},"server_tool_use":{"web_search_requests":0,"web_fetch_requests":0},"service_tier":"standard","cache_creation":{"ephemeral_1h_input_tokens":16155,"ephemeral_5m_input_tokens":0},"inference_geo":"global","iterations":[{"input_tokens":2,"output_tokens":169,"cache_read_input_tokens":24215,"cache_creation_input_tokens":16155,"cache_creation":{"ephemeral_5m_input_tokens":0,"ephemeral_1h_input_tokens":16155},"type":"message"}],"speed":"standard","fallback_credit":null}},"sessionId":"d1260f41-9227-4c68-b3fd-038e662f23ee"}
{"type":"assistant","isSidechain":false,"uuid":"4af5f3bd-79b1-45eb-8041-0036a30cfdab","timestamp":"2026-12-07T23:36:03.028Z","message":{"id":"msg_011ChoF4PvqcaBZDsAvGYUcX","model":"claude-haiku-5-5","role":"assistant","content":[{"type":"thinking","thinking":"\u2026"}],"usage":{"input_tokens":2,"cache_creation_input_tokens":481,"cache_read_input_tokens":40370,"output_tokens":142,"output_tokens_details":{"thinking_tokens":87},"server_tool_use":{"web_search_requests":0,"web_fetch_requests":0},"service_tier":"standard","cache_creation":{"ephemeral_1h_input_tokens":481,"ephemeral_5m_input_tokens":0},"inference_geo":"global","iterations":[{"input_tokens":2,"output_tokens":142,"cache_read_input_tokens":40370,"cache_creation_input_tokens":481,"cache_creation":{"ephemeral_5m_input_tokens":0,"ephemeral_1h_input_tokens":481},"type":"message"}],"speed":"standard","fallback_credit":null}},"sessionId":"d1260f41-9227-4c68-b3fd-038e662f23ee"}
{"type":"assistant","isSidechain":false,"uuid":"49cceee5-d07a-4f6b-bc9c-b67792018215","timestamp":"2026-12-07T23:36:03.264Z","message":{"id":"msg_011ChoF4PvqcaBZDsAvGYUcX","model":"claude-haiku-5-5","role":"assistant","content":[{"type":"text","text":"notes.txt contains \"hello\", but `echo hi > out.txt` was blocked pending approval, so I didn't create out.txt; approve it and I'll run it."}],"usage":{"input_tokens":2,"cache_creation_input_tokens":481,"cache_read_input_tokens":40370,"output_tokens":142,"output_tokens_details":{"thinking_tokens":87},"server_tool_use":{"web_search_requests":0,"web_fetch_requests":0},"service_tier":"standard","cache_creation":{"ephemeral_1h_input_tokens":481,"ephemeral_5m_input_tokens":0},"inference_geo":"global","iterations":[{"input_tokens":2,"output_tokens":142,"cache_read_input_tokens":40370,"cache_creation_input_tokens":481,"cache_creation":{"ephemeral_5m_input_tokens":0,"ephemeral_1h_input_tokens":481},"type":"message"}],"speed":"standard","fallback_credit":null}},"sessionId":"d1260f41-9227-4c68-b3fd-038e662f23ee"}
{"type":"cost-state","sessionId":"d1260f41-9227-4c68-b3fd-038e662f23ee","totalCostUSD":0.00425955,"totalAPIDuration":3406,"totalAPIDurationWithoutRetries":3401,"totalToolDuration":32,"totalLinesAdded":0,"totalLinesRemoved":0,"totalDuration":3974,"startTime":1796686559351,"modelUsage":{"claude-haiku-5-5":{"inputTokens":1205,"outputTokens":332,"thinkingTokens":87,"cacheReadInputTokens":64585,"cacheCreationInputTokens":16636,"cacheCreationEphemeral5mInputTokens":0,"cacheCreationEphemeral1hInputTokens":16636,"webSearchRequests":0,"costUSD":0.00425955}},"hasUnknownModelCost":false}
"""#

    // MARK: OpenCode (through Glance's plugin)

    static let openCodeSessionCreated = #"""
{"hook_event_name":"session.created","event":{"id":"evt_257398d36001HbRQevjFLv4fdy","created":1796759719222,"type":"session.created","durable":{"aggregateID":"ses_da8c672ccffeaioXCt7du1v6p4","seq":0,"version":1},"location":{"directory":"/home/dev/proj"},"data":{"sessionID":"ses_da8c672ccffeaioXCt7du1v6p4","projectID":"60110ff32f83aeea2b4bcee92bf902862d972f51","location":{"directory":"/home/dev/proj"},"subpath":"","slug":"shiny-lagoon","title":"New session","version":"2.4.5"}},"server":{"pid":4242,"version":"2.4.5"}}
"""#

    static let openCodeInboxEnqueued = #"""
{"hook_event_name":"session.inbox.enqueued","event":{"id":"evt_257398d3c001ZtVSVosCUncWf8","created":1796759719228,"type":"session.inbox.enqueued","durable":{"aggregateID":"ses_da8c672ccffeaioXCt7du1v6p4","seq":1,"version":1},"location":{"directory":"/home/dev/proj"},"data":{"sessionID":"ses_da8c672ccffeaioXCt7du1v6p4","inboxID":"msg_257398d3b0010p89jh3wTMDrCi","item":{"type":"user","payload":{"text":"Please RUN the fifth thing"},"delivery":"steer"}}},"server":{"pid":4242,"version":"2.4.5"}}
"""#

    static let openCodeExecutionStarted = #"""
{"hook_event_name":"session.execution.started","event":{"id":"evt_257398d3f001HQXnKh8V0LSHGP","created":1796759719231,"type":"session.execution.started","durable":{"aggregateID":"ses_da8c672ccffeaioXCt7du1v6p4","seq":2,"version":1},"data":{"sessionID":"ses_da8c672ccffeaioXCt7du1v6p4"}},"server":{"pid":4242,"version":"2.4.5"}}
"""#

    static let openCodeStepStarted = #"""
{"hook_event_name":"session.step.started","event":{"id":"evt_25739a61a001yBne69P1qBr1EC","created":1796759725594,"type":"session.step.started","durable":{"aggregateID":"ses_da8c672ccffeaioXCt7du1v6p4","seq":13,"version":1},"location":{"directory":"/home/dev/proj"},"data":{"sessionID":"ses_da8c672ccffeaioXCt7du1v6p4","assistantMessageID":"msg_25739a60e001DFdA7Bnunj520h","agent":"build","model":{"id":"stub-1","providerID":"stub"},"snapshot":"4b825dc642cb6eb9a060e54bf8d69288fbee4904","started":1796759725586}},"server":{"pid":4242,"version":"2.4.5"}}
"""#

    static let openCodeToolCalled = #"""
{"hook_event_name":"session.tool.called","event":{"id":"evt_257398d66001iVyKb69zVQrQYg","created":1796759719270,"type":"session.tool.called","durable":{"aggregateID":"ses_da8c672ccffeaioXCt7du1v6p4","seq":9,"version":1},"location":{"directory":"/home/dev/proj"},"data":{"sessionID":"ses_da8c672ccffeaioXCt7du1v6p4","assistantMessageID":"msg_257398d4d001H2HzM2tSdBXc8F","id":"call_stub_1","input":{"command":"echo glance-e2e"},"executed":false}},"server":{"pid":4242,"version":"2.4.5"},"tool":"shell"}
"""#

    static let openCodeToolSuccess = #"""
{"hook_event_name":"session.tool.success","event":{"id":"evt_25739a5fd0012YAQqB7bPuuijG","created":1796759725565,"type":"session.tool.success","durable":{"aggregateID":"ses_da8c672ccffeaioXCt7du1v6p4","seq":11,"version":2},"location":{"directory":"/home/dev/proj"},"data":{"sessionID":"ses_da8c672ccffeaioXCt7du1v6p4","assistantMessageID":"msg_257398d4d001H2HzM2tSdBXc8F","id":"call_stub_1","content":[{"type":"text","text":"glance-e2e\n"}],"metadata":{"status":"completed","truncated":false,"exit":0},"executed":false}},"server":{"pid":4242,"version":"2.4.5"},"tool":"shell"}
"""#

    static let openCodePermissionAsked = #"""
{"hook_event_name":"permission.asked","event":{"id":"evt_257398d6d002MDMMn5P8xGNsnM","created":1796759719277,"type":"permission.asked","location":{"directory":"/home/dev/proj"},"data":{"id":"per_257398d6d001gnCjwk1oh0nMyb","sessionID":"ses_da8c672ccffeaioXCt7du1v6p4","action":"shell","resources":["echo glance-e2e"],"save":["echo *"],"source":{"type":"tool","messageID":"msg_257398d4d001H2HzM2tSdBXc8F","id":"call_stub_1"}}},"server":{"pid":4242,"version":"2.4.5"}}
"""#

    static let openCodeFormCreated = #"""
{"hook_event_name":"form.created","event":{"id":"evt_25736a587002rakQurOC3ejgfd","created":1796759528839,"type":"form.created","location":{"directory":"/home/dev/proj"},"data":{"form":{"id":"frm_25736a587001Xj6zdMuiDPNHE7","sessionID":"ses_da8c95aa1ffezl5WKU4iCXveM2","title":"Questions","metadata":{"kind":"question","tool":{"messageID":"msg_25736a571001PkQFVdbtnWndK0","id":"call_stub_q"}},"fields":[{"key":"q0","title":"Runner","description":"Which test runner should the project use?","type":"string","options":[{"value":"vitest","label":"vitest","description":"fast"},{"value":"jest","label":"jest","description":"common"}],"custom":true}]}}},"server":{"pid":4242,"version":"2.4.5"}}
"""#

    static let openCodeTextEnded = #"""
{"hook_event_name":"session.text.ended","event":{"id":"evt_25739a61f002Oen4eO9GdgkfH2","created":1796759725599,"type":"session.text.ended","durable":{"aggregateID":"ses_da8c672ccffeaioXCt7du1v6p4","seq":16,"version":1},"location":{"directory":"/home/dev/proj"},"data":{"sessionID":"ses_da8c672ccffeaioXCt7du1v6p4","assistantMessageID":"msg_25739a60e001DFdA7Bnunj520h","ordinal":0,"text":"All done. "}},"server":{"pid":4242,"version":"2.4.5"}}
"""#

    static let openCodeUsageUpdated = #"""
{"hook_event_name":"session.usage.updated","event":{"id":"evt_25739a6280016cfcTdUoS1fJFg","created":1796759725608,"type":"session.usage.updated","data":{"sessionID":"ses_da8c672ccffeaioXCt7du1v6p4","cost":0.00855,"tokens":{"input":2400,"output":90,"reasoning":0,"cache":{"read":0,"write":0}}}},"server":{"pid":4242,"version":"2.4.5"}}
"""#

    static let openCodeExecutionSucceeded = #"""
{"hook_event_name":"session.execution.succeeded","event":{"id":"evt_25739a62a001Vqnf1cIpvI7G8k","created":1796759725610,"type":"session.execution.succeeded","durable":{"aggregateID":"ses_da8c672ccffeaioXCt7du1v6p4","seq":19,"version":1},"data":{"sessionID":"ses_da8c672ccffeaioXCt7du1v6p4"}},"server":{"pid":4242,"version":"2.4.5"}}
"""#

    static let openCodeExecutionFailed = #"""
{"hook_event_name":"session.execution.failed","event":{"id":"evt_25736bfe5001CFFTNQ7tGx4202","created":1796759535589,"type":"session.execution.failed","durable":{"aggregateID":"ses_da8c9404effem2fRggK1a85q3E","seq":7,"version":1},"data":{"sessionID":"ses_da8c9404effem2fRggK1a85q3E","error":{"type":"provider.invalid-request","message":"stub provider says no","status":400,"response":{"body":"{\"error\": {\"message\": \"stub provider says no\", \"type\": \"invalid_request_error\"}}"}}}},"server":{"pid":4242,"version":"2.4.5"}}
"""#

    // A session that existed before the plugin heard of it: OpenCode's own
    // `session.get` reply (2.4.5), with the totals of a later moment.
    static let openCodeSessionSeen = #"""
{"hook_event_name":"session.seen","session":{"id":"ses_da8cf6c7affeBOkklowgad9EQx","projectID":"60f2d29920bf0a4a4a5b6dc1501e9448da1b6b7d","cost":0.00855,"tokens":{"input":2400,"output":90,"reasoning":0,"cache":{"read":0,"write":0}},"time":{"created":1796759131015,"updated":1796759131020,"busy":1796759131022},"title":"Run it","location":{"directory":"/home/dev/proj"}},"server":{"pid":4242,"version":"2.4.5"}}
"""#
}
