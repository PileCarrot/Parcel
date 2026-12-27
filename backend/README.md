# Parcel AI gateway (development only)

This loopback-only Python 3 service uses DeepSeek to parse natural language into new task drafts. Only the latest input, recent messages of the unsaved batch (at most 12 messages and 6000 Unicode scalars), and currently pending task drafts are sent in the prompt. With the user's permission (off by default), their own notes on what helps them (`userManual`, at most 2000 code points) are sent too; they only shape the reply. No stored task list, calendar, long-term history or credentials are sent in the prompt. With `"mode":"list"` (临时列表 voice input) only the spoken words are sent, and the answer is `{"items":[…]}`. The app clears batch context once it is confirmed or discarded; closing the assistant also resets the session. The iOS app validates the response, asks for confirmation and calls its existing deterministic Scheduler.

## Running locally
1. Get an API key at https://platform.deepseek.com/api_keys and ensure the account has a balance.
2. Recommended: run `python3 backend/start_dev.py` in a private terminal from the repository root. Paste the API key into the hidden input prompt. It runs one synthetic smoke test, then starts the local gateway without saving the key. Alternatively, set `DEEPSEEK_API_KEY` without putting it into a shell command history or the repository (e.g. zsh: `read -s "DEEPSEEK_API_KEY?API key: "; export DEEPSEEK_API_KEY`).
3. If you set the environment variable instead of running the interactive script, run `python3 backend/server.py` from the repository root.
4. Run the **Debug iOS Simulator** app in Xcode and send a test message without private data, such as "明天交测试报告，预计50分钟". Confirm the proposed task and review the schedule before applying.

The gateway listens only on 127.0.0.1:8765. The API key is passed only to the upstream API; the service never logs request bodies. Set `DEEPSEEK_MODEL` optionally to another compatible model. No third-party packages are needed.

This is not a hosted or production-ready service. Release and physical device builds intentionally cannot call it. Before release, replace loopback with an authenticated HTTPS backend, add quotas, abuse controls, privacy disclosures/consent and provider-specific failover. This version supports editing unsaved drafts through dialogue, but does not support editing saved tasks via AI, voice, persistent conversation history, events, subtasks or autonomous rescheduling. Restart the gateway after upgrading; the mobile client requires contextVersion 2 to prevent silent use of the stateless parser. Cancelling the schedule preview retains the confirmed tasks.

Run mocked backend checks: `cd backend && PYTHONDONTWRITEBYTECODE=1 python3 -m unittest -v`.
