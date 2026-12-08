// Real hook payloads, captured from Claude Code 2.1.337 and Codex 0.174.0
// runs in a scratch project (paths and ids anonymised, otherwise verbatim).
// The transcript is a slice of a real Claude Code session transcript.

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
}
