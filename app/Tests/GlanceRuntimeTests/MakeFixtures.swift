// Real Claude Code 2.1.339 (haiku) and Codex 0.174.0 (gpt-6-luna) output from
// glance make runs, trimmed to the fields Glance reads and with paths and ids
// scrubbed. Regenerate by running a job with GLANCE_MAKE_TRACE=DIR.
enum MakeFixtures {
    static let claude: [String] = [
        #"""
{"type": "system", "subtype": "init", "session_id": "d38ef6d5-e40b-46de-9816-7c228c2da6e5", "model": "claude-haiku-5-5"}
"""#,
        #"""
{"type": "assistant", "message": {"role": "assistant", "content": [{"type": "tool_use", "name": "Read", "id": "toolu_01Ho5SGKf3pwLng6wjNwmGrS", "input": {"file_path": "/work/job/BRIEF.md"}}]}, "session_id": "d38ef6d5-e40b-46de-9816-7c228c2da6e5"}
"""#,
        #"""
{"type": "assistant", "message": {"role": "assistant", "content": [{"type": "tool_use", "name": "Glob", "id": "toolu_01EkHE93xjxEbd8XfTRsaf2W", "input": {"pattern": "**/*"}}]}, "session_id": "d38ef6d5-e40b-46de-9816-7c228c2da6e5"}
"""#,
        #"""
{"type": "system", "subtype": "thinking_tokens", "session_id": "d38ef6d5-e40b-46de-9816-7c228c2da6e5"}
"""#,
        #"""
{"type": "system", "subtype": "thinking_tokens", "session_id": "d38ef6d5-e40b-46de-9816-7c228c2da6e5"}
"""#,
        #"""
{"type": "assistant", "message": {"role": "assistant", "content": [{"type": "tool_use", "name": "Read", "id": "toolu_01V9XDsjndJoxDa9KLTmmuPp", "input": {"file_path": "/work/job/reference/draw-commands.md"}}]}, "session_id": "d38ef6d5-e40b-46de-9816-7c228c2da6e5"}
"""#,
        #"""
{"type": "assistant", "message": {"role": "assistant", "content": [{"type": "tool_use", "name": "Read", "id": "toolu_01HdL5scYYZ3v6yFXxPU15TE", "input": {"file_path": "/work/job/glance.ts"}}]}, "session_id": "d38ef6d5-e40b-46de-9816-7c228c2da6e5"}
"""#,
        #"""
{"type": "assistant", "message": {"role": "assistant", "content": [{"type": "tool_use", "name": "Read", "id": "toolu_01HHem5txBHiVKj3PpUG3vqg", "input": {"file_path": "/work/job/reference/examples/world-clock.ts"}}]}, "session_id": "d38ef6d5-e40b-46de-9816-7c228c2da6e5"}
"""#,
        #"""
{"type": "system", "subtype": "thinking_tokens", "session_id": "d38ef6d5-e40b-46de-9816-7c228c2da6e5"}
"""#,
        #"""
{"type": "system", "subtype": "thinking_tokens", "session_id": "d38ef6d5-e40b-46de-9816-7c228c2da6e5"}
"""#,
        #"""
{"type": "system", "subtype": "thinking_tokens", "session_id": "d38ef6d5-e40b-46de-9816-7c228c2da6e5"}
"""#,
        #"""
{"type": "system", "subtype": "thinking_tokens", "session_id": "d38ef6d5-e40b-46de-9816-7c228c2da6e5"}
"""#,
        #"""
{"type": "system", "subtype": "thinking_tokens", "session_id": "d38ef6d5-e40b-46de-9816-7c228c2da6e5"}
"""#,
        #"""
{"type": "system", "subtype": "thinking_tokens", "session_id": "d38ef6d5-e40b-46de-9816-7c228c2da6e5"}
"""#,
        #"""
{"type": "system", "subtype": "thinking_tokens", "session_id": "d38ef6d5-e40b-46de-9816-7c228c2da6e5"}
"""#,
        #"""
{"type": "system", "subtype": "thinking_tokens", "session_id": "d38ef6d5-e40b-46de-9816-7c228c2da6e5"}
"""#,
        #"""
{"type": "system", "subtype": "thinking_tokens", "session_id": "d38ef6d5-e40b-46de-9816-7c228c2da6e5"}
"""#,
        #"""
{"type": "system", "subtype": "thinking_tokens", "session_id": "d38ef6d5-e40b-46de-9816-7c228c2da6e5"}
"""#,
        #"""
{"type": "system", "subtype": "thinking_tokens", "session_id": "d38ef6d5-e40b-46de-9816-7c228c2da6e5"}
"""#,
        #"""
{"type": "system", "subtype": "thinking_tokens", "session_id": "d38ef6d5-e40b-46de-9816-7c228c2da6e5"}
"""#,
        #"""
{"type": "assistant", "message": {"role": "assistant", "content": [{"type": "tool_use", "name": "Write", "id": "toolu_01LaE9L3tjtkWtW2W693ro6M", "input": {"file_path": "/work/job/widget.ts"}}]}, "session_id": "d38ef6d5-e40b-46de-9816-7c228c2da6e5"}
"""#,
        #"""
{"type": "system", "subtype": "thinking_tokens", "session_id": "d38ef6d5-e40b-46de-9816-7c228c2da6e5"}
"""#,
        #"""
{"type": "system", "subtype": "thinking_tokens", "session_id": "d38ef6d5-e40b-46de-9816-7c228c2da6e5"}
"""#,
        #"""
{"type": "assistant", "message": {"role": "assistant", "content": [{"type": "tool_use", "name": "Write", "id": "toolu_0138PtBottbSKjb3kN9uUtHd", "input": {"file_path": "/work/job/manifest.json"}}]}, "session_id": "d38ef6d5-e40b-46de-9816-7c228c2da6e5"}
"""#,
        #"""
{"type": "assistant", "message": {"role": "assistant", "content": [{"type": "tool_use", "name": "Bash", "id": "toolu_01E8p8W1wvZ9qgzYtrTAiEEv", "input": {"command": "./preview", "description": "Run widget preview and checks"}}]}, "session_id": "d38ef6d5-e40b-46de-9816-7c228c2da6e5"}
"""#,
        #"""
{"type": "system", "subtype": "task_started", "session_id": "d38ef6d5-e40b-46de-9816-7c228c2da6e5"}
"""#,
        #"""
{"type": "system", "subtype": "task_notification", "session_id": "d38ef6d5-e40b-46de-9816-7c228c2da6e5"}
"""#,
        #"""
{"type": "system", "subtype": "thinking_tokens", "session_id": "d38ef6d5-e40b-46de-9816-7c228c2da6e5"}
"""#,
        #"""
{"type": "system", "subtype": "thinking_tokens", "session_id": "d38ef6d5-e40b-46de-9816-7c228c2da6e5"}
"""#,
        #"""
{"type": "system", "subtype": "thinking_tokens", "session_id": "d38ef6d5-e40b-46de-9816-7c228c2da6e5"}
"""#,
        #"""
{"type": "system", "subtype": "thinking_tokens", "session_id": "d38ef6d5-e40b-46de-9816-7c228c2da6e5"}
"""#,
        #"""
{"type": "assistant", "message": {"role": "assistant", "content": [{"type": "tool_use", "name": "Edit", "id": "toolu_0143cX2VfdYxPYLiGgHEyb6m", "input": {"file_path": "/work/job/widget.ts"}}]}, "session_id": "d38ef6d5-e40b-46de-9816-7c228c2da6e5"}
"""#,
        #"""
{"type": "assistant", "message": {"role": "assistant", "content": [{"type": "tool_use", "name": "Bash", "id": "toolu_01RUN1YEiQhpApqwAc6Pw8E5", "input": {"command": "./preview", "description": "Re-run preview after switching to flat background"}}]}, "session_id": "d38ef6d5-e40b-46de-9816-7c228c2da6e5"}
"""#,
        #"""
{"type": "system", "subtype": "task_started", "session_id": "d38ef6d5-e40b-46de-9816-7c228c2da6e5"}
"""#,
        #"""
{"type": "system", "subtype": "task_notification", "session_id": "d38ef6d5-e40b-46de-9816-7c228c2da6e5"}
"""#,
        #"""
{"type": "system", "subtype": "thinking_tokens", "session_id": "d38ef6d5-e40b-46de-9816-7c228c2da6e5"}
"""#,
        #"""
{"type": "system", "subtype": "thinking_tokens", "session_id": "d38ef6d5-e40b-46de-9816-7c228c2da6e5"}
"""#,
        #"""
{"type": "system", "subtype": "thinking_tokens", "session_id": "d38ef6d5-e40b-46de-9816-7c228c2da6e5"}
"""#,
        #"""
{"type": "assistant", "message": {"role": "assistant", "content": [{"type": "tool_use", "name": "Edit", "id": "toolu_01YNr4RbaKW88ruwsV1aVJZK", "input": {"file_path": "/work/job/widget.ts"}}]}, "session_id": "d38ef6d5-e40b-46de-9816-7c228c2da6e5"}
"""#,
        #"""
{"type": "assistant", "message": {"role": "assistant", "content": [{"type": "tool_use", "name": "Bash", "id": "toolu_01WeNe3zjpyTnEXF5WtVJL7G", "input": {"command": "./preview", "description": "Re-run preview with rounded coordinates"}}]}, "session_id": "d38ef6d5-e40b-46de-9816-7c228c2da6e5"}
"""#,
        #"""
{"type": "system", "subtype": "task_started", "session_id": "d38ef6d5-e40b-46de-9816-7c228c2da6e5"}
"""#,
        #"""
{"type": "system", "subtype": "task_notification", "session_id": "d38ef6d5-e40b-46de-9816-7c228c2da6e5"}
"""#,
        #"""
{"type": "system", "subtype": "thinking_tokens", "session_id": "d38ef6d5-e40b-46de-9816-7c228c2da6e5"}
"""#,
        #"""
{"type": "system", "subtype": "thinking_tokens", "session_id": "d38ef6d5-e40b-46de-9816-7c228c2da6e5"}
"""#,
        #"""
{"type": "system", "subtype": "thinking_tokens", "session_id": "d38ef6d5-e40b-46de-9816-7c228c2da6e5"}
"""#,
        #"""
{"type": "assistant", "message": {"role": "assistant", "content": [{"type": "tool_use", "name": "Edit", "id": "toolu_01UtoRTWnW5TGsDcP8Zc6pmb", "input": {"file_path": "/work/job/widget.ts"}}]}, "session_id": "d38ef6d5-e40b-46de-9816-7c228c2da6e5"}
"""#,
        #"""
{"type": "assistant", "message": {"role": "assistant", "content": [{"type": "tool_use", "name": "Edit", "id": "toolu_01Rdc9zMYQtwZrrJrYyyzdAS", "input": {"file_path": "/work/job/widget.ts"}}]}, "session_id": "d38ef6d5-e40b-46de-9816-7c228c2da6e5"}
"""#,
        #"""
{"type": "assistant", "message": {"role": "assistant", "content": [{"type": "tool_use", "name": "Bash", "id": "toolu_01Txrsq7W3bfJfajjimmhayr", "input": {"command": "./preview", "description": "Preview at 4 frames per second with background restored"}}]}, "session_id": "d38ef6d5-e40b-46de-9816-7c228c2da6e5"}
"""#,
        #"""
{"type": "system", "subtype": "task_started", "session_id": "d38ef6d5-e40b-46de-9816-7c228c2da6e5"}
"""#,
        #"""
{"type": "system", "subtype": "task_notification", "session_id": "d38ef6d5-e40b-46de-9816-7c228c2da6e5"}
"""#,
        #"""
{"type": "assistant", "message": {"role": "assistant", "content": [{"type": "text", "text": "The check passes at 4 frames a second (25 KB/s, under the 30 KB/s budget). Now I'll look at the three pictures."}]}, "session_id": "d38ef6d5-e40b-46de-9816-7c228c2da6e5"}
"""#,
        #"""
{"type": "assistant", "message": {"role": "assistant", "content": [{"type": "tool_use", "name": "Read", "id": "toolu_0118dLFwN83PKySz9qUDHA5h", "input": {"file_path": "/work/job/previews/neon.png"}}]}, "session_id": "d38ef6d5-e40b-46de-9816-7c228c2da6e5"}
"""#,
        #"""
{"type": "assistant", "message": {"role": "assistant", "content": [{"type": "tool_use", "name": "Read", "id": "toolu_01NgvKf8VrJ4C6p7AHXjXtwC", "input": {"file_path": "/work/job/previews/amber.png"}}]}, "session_id": "d38ef6d5-e40b-46de-9816-7c228c2da6e5"}
"""#,
        #"""
{"type": "assistant", "message": {"role": "assistant", "content": [{"type": "tool_use", "name": "Read", "id": "toolu_013Vkd7oyy4v5NWzwajJhmA1", "input": {"file_path": "/work/job/previews/matrix.png"}}]}, "session_id": "d38ef6d5-e40b-46de-9816-7c228c2da6e5"}
"""#,
        #"""
{"type": "system", "subtype": "thinking_tokens", "session_id": "d38ef6d5-e40b-46de-9816-7c228c2da6e5"}
"""#,
        #"""
{"type": "system", "subtype": "thinking_tokens", "session_id": "d38ef6d5-e40b-46de-9816-7c228c2da6e5"}
"""#,
        #"""
{"type": "system", "subtype": "thinking_tokens", "session_id": "d38ef6d5-e40b-46de-9816-7c228c2da6e5"}
"""#,
        #"""
{"type": "assistant", "message": {"role": "assistant", "content": [{"type": "text", "text": "The Cube page is written and passes `./preview`. I looked at all three pictures (neon, amber, matrix): the cube is centred and clear of the header and the clock, and the time reads as the biggest thing below it in every theme.\n\nThe page shows a slowly turning wireframe cube, with front edges bright "}]}, "session_id": "d38ef6d5-e40b-46de-9816-7c228c2da6e5"}
"""#,
        #"""
{"type": "result", "subtype": "success", "is_error": false, "duration_ms": 78028, "num_turns": 19, "total_cost_usd": 0.015414390000000002, "session_id": "d38ef6d5-e40b-46de-9816-7c228c2da6e5", "result": "The Cube page is written and passes `./preview`. I looked at all three pictures (neon, amber, matrix): the cube is centred and clear of the header and the clock, and the time reads as the biggest thing below it in every theme.\n\nThe page shows a slowly turning wireframe cube, with front edges bright ", "usage": {"input_tokens": 26, "output_tokens": 10006}}
"""#,
    ]
    static let codex: [String] = [
        #"""
{"type": "thread.started", "thread_id": "01a25355-ee9d-7943-beda-6e86432b7703"}
"""#,
        #"""
{"type": "turn.started"}
"""#,
        #"""
{"type": "item.completed", "item": {"id": "item_0", "type": "agent_message", "text": "I’ll read the full brief first, then build the page to its requirements and use `./preview` to inspect the rendered result before I wrap up."}}
"""#,
        #"""
{"type": "item.started", "item": {"id": "item_1", "type": "command_execution", "command": "/usr/bin/bash -lc \"cat BRIEF.md && printf '\\\\n--- files ---\\\\n' && rg --files -g '\"'!node_modules'\"' | head -80\"", "aggregated_output": "", "exit_code": null, "status": "in_progress"}}
"""#,
        #"""
{"type": "item.completed", "item": {"id": "item_1", "type": "command_execution", "command": "/usr/bin/bash -lc \"cat BRIEF.md && printf '\\\\n--- files ---\\\\n' && rg --files -g '\"'!node_modules'\"' | head -80\"", "aggregated_output": "# The widget brief\n\nHow to write a good Glance page as a widget script. This is the brief Glance gives a coding agent when you ask it to [make a page](make.md), and it works just as well for a person:", "exit_code": 0, "status": "completed"}}
"""#,
        #"""
{"type": "item.completed", "item": {"id": "item_2", "type": "agent_message", "text": "The brief calls for a live, keyless weather source and a three-theme visual review. I’m checking the helper’s data/error behavior and examples, then I’ll try Open-Meteo through the provided `./try` wrapper so the widget handles the actual response."}}
"""#,
        #"""
{"type": "item.started", "item": {"id": "item_3", "type": "command_execution", "command": "/usr/bin/bash -lc \"sed -n '1,240p' reference/examples/load-radar.ts && sed -n '1,240p' reference/examples/world-clock.ts && sed -n '1,220p' glance.ts && ./try curl -s 'https://api.open-meteo.com/v1/forecast?latitude=52.3676&longitude=4.9041&current=temperature_2m,wind_speed_10m,weather_code&timezone=Europe%2FAmsterdam'\"", "aggregated_output": "", "exit_code": null, "status": "in_progress"}}
"""#,
        #"""
{"type": "item.completed", "item": {"id": "item_3", "type": "command_execution", "command": "/usr/bin/bash -lc \"sed -n '1,240p' reference/examples/load-radar.ts && sed -n '1,240p' reference/examples/world-clock.ts && sed -n '1,220p' glance.ts && ./try curl -s 'https://api.open-meteo.com/v1/forecast?latitude=52.3676&longitude=4.9041&current=temperature_2m,wind_speed_10m,weather_code&timezone=Europe%2FAmsterdam'\"", "aggregated_output": "// glance: title=\"Radar\"\n//\n// An animated radar sweep over this machine's CPU cores: each blip is a core,\n// further out the busier it is. Below, the CPU history and memory. Runs\n// continuously at 8", "exit_code": 0, "status": "completed"}}
"""#,
        #"""
{"type": "item.started", "item": {"id": "item_4", "type": "command_execution", "command": "/usr/bin/bash -lc \"cat > widget.ts <<'EOF'\n// glance: interval=10m title=\\\"Weather\\\" timeout=15\nimport { draw, show, type Command } from \\\"./glance.ts\\\";\n\nconst url = \\\"https://api.open-meteo.com/v1/forecast?latitude=52.3676&longitude=4.9041&current=temperature_2m,wind_speed_10m,weather_code&timezone=Europe%2FAmsterdam\\\";\nconst conditions: Record<number, string> = {\n  0: \\\"CLEAR\\\", 1: \\\"CLEAR\\\", 2: \\\"CLOUDY\\\", 3: \\\"OVERCAST\\\",\n  45: \\\"FOGGY\\\", 48: \\\"FOGGY\\\", 51: \\\"DRIZZLE\\\", 53: \\\"DRIZZLE\\\", 55: \\\"DRIZZLE\\\",\n  56: \\\"DRIZZLE\\\", 57: \\\"DRIZZLE\\\", 61: \\\"RAINY\\\", 63: \\\"RAINY\\\", 65: \\\"RAINY\\\",\n  66: \\\"RAINY\\\", 67: \\\"RAINY\\\", 71: \\\"SNOWY\\\", 73: \\\"SNOWY\\\", 75: \\\"SNOWY\\\", 77: \\\"SNOWY\\\",\n  80: \\\"SHOWERS\\\", 81: \\\"SHOWERS\\\", 82: \\\"SHOWERS\\\", 85: \\\"SNOWY\\\", 86: \\\"SNOWY\\\",\n  95: \\\"STORMY\\\", 96: \\\"STORMY\\\", 99: \\\"STORMY\\\",\n};\n\nasync function main() {\n  try {\n    const response = await fetch(url, { signal: AbortSignal.timeout(8000) });\n    if (\"'!response.ok) throw new Error(`Weather service returned ${response.status}`);\n    const data = await response.json();\n    const current = data.current;\n    if (!current || !Number.isFinite(current.temperature_2m) || !Number.isFinite(current.wind_speed_10m)) {\n      throw new Error(\"Weather data is incomplete\");\n    }\n    const c = conditions[current.weather_code] ?? \"UNKNOWN\";\n    const temp = Math.round(current.temperature_2m);\n    const wind = Math.round(current.wind_speed_10m);\n    const page: Command[] = [draw.background(), draw.header(\"AMSTERDAM WEATHER\")];\n    page.push(\n      draw.text(String(temp), 146, 37, { font: \"numeralHuge\", color: \"accent\", align: \"center\" }),\n      draw.text(\"°C\", 234, 91, { font: \"titleLarge\", color: \"dim\" }),\n      draw.text(c, 160, 143, { font: \"displayLarge\", color: \"accent2\", align: \"center\", maxWidth: 288 }),\n      draw.line([64, 202], [256, 202], { color: \"edge\" }),\n      draw.text(\"WIND\", 110, 211, { font: \"small\", color: \"dim\", align: \"right\" }),\n      draw.text(`${wind} KM/H`, 210, 207, { font: \"labelBold\", color: \"text\" }),\n    );\n    show(page);\n  } catch (error) {\n    const page: Command[] = [draw.background(), draw.header(\"AMSTERDAM WEATHER\")];\n    page.push(\n      draw.text(\"OFFLINE\", 160, 76, { font: \"display\", color: \"warn\", align: \"center\" }),\n      draw.text(\"WEATHER DATA UNAVAILABLE\", 160, 122, { font: \"small\", color: \"dim\", align: \"center\" }),\n      draw.text(\"TAP TO RETRY\", 160, 144, { font: \"small\", color: \"dim\", align: \"center\" }),\n    );\n    show(page);\n    console.error(error instanceof Error ? error.message : String(error));\n  }\n}\n\nawait main();\nEOF\ncat > manifest.json <<'\"'EOF'\n{\n  \\\"feasible\\\": true,\n  \\\"name\\\": \\\"current-weather\\\",\n  \\\"title\\\": \\\"Weather\\\",\n  \\\"summary\\\": \\\"Current Amsterdam temperature, wind speed and a one-word weather condition.\\\",\n  \\\"data\\\": [\\\"Open-Meteo current weather API (latitude 52.3676, longitude 4.9041)\\\"],\n  \\\"refresh\\\": \\\"every 10 minutes\\\",\n  \\\"touch\\\": \\\"tap to refresh\\\",\n  \\\"notes\\\": \\\"Displays OFFLINE when the weather request fails or returns incomplete data. Temperature is rounded to the nearest degree Celsius; wind is km/h.\\\"\n}\nEOF\n./preview\"", "aggregated_output": "", "exit_code": null, "status": "in_progress"}}
"""#,
        #"""
{"type": "item.completed", "item": {"id": "item_4", "type": "command_execution", "command": "/usr/bin/bash -lc \"cat > widget.ts <<'EOF'\n// glance: interval=10m title=\\\"Weather\\\" timeout=15\nimport { draw, show, type Command } from \\\"./glance.ts\\\";\n\nconst url = \\\"https://api.open-meteo.com/v1/forecast?latitude=52.3676&longitude=4.9041&current=temperature_2m,wind_speed_10m,weather_code&timezone=Europe%2FAmsterdam\\\";\nconst conditions: Record<number, string> = {\n  0: \\\"CLEAR\\\", 1: \\\"CLEAR\\\", 2: \\\"CLOUDY\\\", 3: \\\"OVERCAST\\\",\n  45: \\\"FOGGY\\\", 48: \\\"FOGGY\\\", 51: \\\"DRIZZLE\\\", 53: \\\"DRIZZLE\\\", 55: \\\"DRIZZLE\\\",\n  56: \\\"DRIZZLE\\\", 57: \\\"DRIZZLE\\\", 61: \\\"RAINY\\\", 63: \\\"RAINY\\\", 65: \\\"RAINY\\\",\n  66: \\\"RAINY\\\", 67: \\\"RAINY\\\", 71: \\\"SNOWY\\\", 73: \\\"SNOWY\\\", 75: \\\"SNOWY\\\", 77: \\\"SNOWY\\\",\n  80: \\\"SHOWERS\\\", 81: \\\"SHOWERS\\\", 82: \\\"SHOWERS\\\", 85: \\\"SNOWY\\\", 86: \\\"SNOWY\\\",\n  95: \\\"STORMY\\\", 96: \\\"STORMY\\\", 99: \\\"STORMY\\\",\n};\n\nasync function main() {\n  try {\n    const response = await fetch(url, { signal: AbortSignal.timeout(8000) });\n    if (\"'!response.ok) throw new Error(`Weather service returned ${response.status}`);\n    const data = await response.json();\n    const current = data.current;\n    if (!current || !Number.isFinite(current.temperature_2m) || !Number.isFinite(current.wind_speed_10m)) {\n      throw new Error(\"Weather data is incomplete\");\n    }\n    const c = conditions[current.weather_code] ?? \"UNKNOWN\";\n    const temp = Math.round(current.temperature_2m);\n    const wind = Math.round(current.wind_speed_10m);\n    const page: Command[] = [draw.background(), draw.header(\"AMSTERDAM WEATHER\")];\n    page.push(\n      draw.text(String(temp), 146, 37, { font: \"numeralHuge\", color: \"accent\", align: \"center\" }),\n      draw.text(\"°C\", 234, 91, { font: \"titleLarge\", color: \"dim\" }),\n      draw.text(c, 160, 143, { font: \"displayLarge\", color: \"accent2\", align: \"center\", maxWidth: 288 }),\n      draw.line([64, 202], [256, 202], { color: \"edge\" }),\n      draw.text(\"WIND\", 110, 211, { font: \"small\", color: \"dim\", align: \"right\" }),\n      draw.text(`${wind} KM/H`, 210, 207, { font: \"labelBold\", color: \"text\" }),\n    );\n    show(page);\n  } catch (error) {\n    const page: Command[] = [draw.background(), draw.header(\"AMSTERDAM WEATHER\")];\n    page.push(\n      draw.text(\"OFFLINE\", 160, 76, { font: \"display\", color: \"warn\", align: \"center\" }),\n      draw.text(\"WEATHER DATA UNAVAILABLE\", 160, 122, { font: \"small\", color: \"dim\", align: \"center\" }),\n      draw.text(\"TAP TO RETRY\", 160, 144, { font: \"small\", color: \"dim\", align: \"center\" }),\n    );\n    show(page);\n    console.error(error instanceof Error ? error.message : String(error));\n  }\n}\n\nawait main();\nEOF\ncat > manifest.json <<'\"'EOF'\n{\n  \\\"feasible\\\": true,\n  \\\"name\\\": \\\"current-weather\\\",\n  \\\"title\\\": \\\"Weather\\\",\n  \\\"summary\\\": \\\"Current Amsterdam temperature, wind speed and a one-word weather condition.\\\",\n  \\\"data\\\": [\\\"Open-Meteo current weather API (latitude 52.3676, longitude 4.9041)\\\"],\n  \\\"refresh\\\": \\\"every 10 minutes\\\",\n  \\\"touch\\\": \\\"tap to refresh\\\",\n  \\\"notes\\\": \\\"Displays OFFLINE when the weather request fails or returns incomplete data. Temperature is rounded to the nearest degree Celsius; wind is km/h.\\\"\n}\nEOF\n./preview\"", "aggregated_output": "CHECK widget.ts (Weather): PASSED\nfirst frame after 0.2 s\nruns every 600 s and exits in between\nfull repaint 15.6 KB of the 45 KB budget\ntouch: tap at 160,130: ran again and drew 1 frame(s)\nran sandbo", "exit_code": 0, "status": "completed"}}
"""#,
        #"""
{"type": "item.completed", "item": {"id": "item_5", "type": "agent_message", "text": "The widget and manifest are in place, with rounded Celsius, wind in km/h, and a concise WMO condition label. The first preview is still running; once it finishes I’ll inspect all three theme images and adjust any layout issues the preview or images reveal."}}
"""#,
        #"""
{"type": "item.completed", "item": {"id": "item_6", "type": "agent_message", "text": "Created [widget.ts](/work/job/x) and [manifest.json](/work/job/x"}}
"""#,
        #"""
{"type": "turn.completed", "usage": {"input_tokens": 154749, "cached_input_tokens": 118272, "cache_write_input_tokens": 0, "output_tokens": 1913, "reasoning_output_tokens": 132}}
"""#,
    ]
}
