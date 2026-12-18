import json
import os
import unittest
from unittest.mock import patch, MagicMock
from server import parse

class ParserTest(unittest.TestCase):
    def test_valid_response_and_secret_boundary(self):
        envelope = {"choices": [{"finish_reason": "stop", "message": {"content": json.dumps({"tasks": [], "reply": "Confirm"})}}]}
        with patch.dict(os.environ, {"DEEPSEEK_API_KEY": "test-only"}), patch("urllib.request.urlopen") as call:
            call.return_value.__enter__.return_value = MagicMock(read=lambda: json.dumps(envelope))
            self.assertEqual(parse({"text": "example", "now": "2026-12-17T12:00:00+00:00", "focusMinutes": 25})["reply"], "Confirm")
            request = call.call_args.args[0]
            self.assertEqual(request.get_header("Authorization"), "Bearer test-only")
            self.assertNotIn(b"test-only", request.data)
    def test_followup_context_and_draft_reaches_provider(self):
        prior = [{"role": "user", "text": "加一个预计两个小时的完善"},
                 {"role": "assistant", "text": "请补充完善什么？"}]
        task = {"title": "完善 app 界面", "estimateMinutes": 120, "due": None, "energy": "medium", "kind": "output", "optional": False}
        envelope = {"choices": [{"finish_reason": "stop", "message": {"content": json.dumps({"tasks": [task], "reply": "待确认", "needsClarification": False})}}]}
        payload = {"text": "完善 app 界面", "now": "2026-12-17T12:00:00+00:00", "focusMinutes": 25,
                   "recentConversation": prior, "pendingTasks": []}
        with patch.dict(os.environ, {"DEEPSEEK_API_KEY": "test-only"}), patch("urllib.request.urlopen") as call:
            call.return_value.__enter__.return_value = MagicMock(read=lambda: json.dumps(envelope))
            result = parse(payload)
            self.assertEqual(result["tasks"][0]["estimateMinutes"], 120)
            self.assertEqual(result["contextVersion"], 2)
            sent = json.loads(json.loads(call.call_args.args[0].data)["messages"][1]["content"])
            self.assertEqual(sent["recentConversation"], prior)
            self.assertEqual(sent["text"], "完善 app 界面")
            payload["pendingTasks"] = [task]
            payload["text"] = "改成90分钟"
            parse(payload)
            sent = json.loads(json.loads(call.call_args.args[0].data)["messages"][1]["content"])
            self.assertEqual(sent["pendingTasks"], [task])
    def test_reject_overlong_context(self):
        with patch("urllib.request.urlopen") as call:
            with self.assertRaises(ValueError):
                parse({"text":"测试", "now":"2026-12-17T12:00:00+00:00", "focusMinutes":25,
                       "recentConversation":[{"role":"user","text":"x"*2000}]*4})
            call.assert_not_called()

    def test_bad_input_never_calls_provider(self):
        with patch("urllib.request.urlopen") as call:
            with self.assertRaises(ValueError):
                parse({"text": "x" * 2001, "now": "2026-12-17T12:00:00+00:00", "focusMinutes": 25})
            call.assert_not_called()

if __name__ == "__main__":
    unittest.main()
