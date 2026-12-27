import json
import os
import unittest
from unittest.mock import patch, MagicMock
from server import MANUAL_SYSTEM, parse

class ParserTest(unittest.TestCase):
    def test_user_manual(self):
        payload = dict(text="写不动了", now="2026-12-17T12:00:00Z", focusMinutes=25, taskVersion=4)
        with patch.dict(os.environ, {"DEEPSEEK_API_KEY": "test"}), patch("urllib.request.urlopen") as call:
            call.return_value.__enter__.return_value.read.side_effect = lambda: json.dumps({
                "choices": [{"finish_reason": "stop", "message": {"content": '{"tasks":[],"reply":"ok"}'}}]})
            def sent():
                system, user = json.loads(call.call_args.args[0].data)["messages"]
                return system["content"], json.loads(user["content"])
            parse(dict(payload, userManual=" 累的时候先吃饭 "))
            system, user = sent()
            self.assertEqual(user["userManual"], "累的时候先吃饭")
            self.assertTrue(system.endswith(MANUAL_SYSTEM))
            for other in [payload, dict(payload, userManual=" "), dict(payload, userManual="x", taskVersion=3)]:
                parse(other)
                system, user = sent()
                self.assertNotIn("userManual", user)
                self.assertNotIn("userManual", system)
            for invalid in [["x"], "x"*2001]:
                with self.assertRaises(ValueError):
                    parse(dict(payload, userManual=invalid))

    def test_goal_protocol(self):
        goals = {"week": ["🌱"*60]*10, "month": ["阅读"]*10, "year": ["学习"]*5, "longTerm": ["设计"]*5}
        plans = [{"scope": "year", "text": "写作"}]
        payload = dict(text="计划", now="2026-12-17T12:00:00Z", focusMinutes=25,
                       taskVersion=4, pendingPlans=plans, goalContext=goals)
        output = dict(tasks=[], plans=plans, reply="确认")
        with patch.dict(os.environ, {"DEEPSEEK_API_KEY": "test"}), patch("urllib.request.urlopen") as call:
            call.return_value.__enter__.return_value.read.side_effect = lambda: json.dumps({
                "choices": [{"finish_reason": "stop", "message": {"content": json.dumps(output)}}]})
            def sent():
                return json.loads(json.loads(call.call_args.args[0].data)["messages"][1]["content"])
            result = parse(payload)
            self.assertEqual(result["taskVersion"], 4)
            self.assertEqual(result["plans"], plans)
            self.assertEqual(sent()["goalContext"], goals)
            self.assertEqual(sent()["pendingPlans"], plans)
            parse(dict(payload, goalContext={"week": []}, utcOffsetMinutes=480))
            self.assertEqual(sent()["localTime"], "2026-12-17T20:00:00+08:00")
            with self.assertRaises(ValueError):
                parse(dict(payload, utcOffsetMinutes=841))
            self.assertNotIn("goalContext", sent())
            for invalid in [None, [], {"x": []}, {"week": [" "]}, {"month": ["x"*61]},
                            dict(goals, year=["x"]*6)]:
                with self.assertRaises(ValueError):
                    parse(dict(payload, goalContext=invalid))
            self.assertNotIn("plans", parse(dict(payload, taskVersion=3)))
            self.assertNotIn("pendingPlans", sent())
            output["plans"] = [{"scope": "tomorrow", "text": "x"}]
            with self.assertRaises(RuntimeError):
                parse(payload)
            with self.assertRaises(ValueError):
                parse(dict(payload, pendingPlans=output["plans"]))


    def test_valid_response_and_secret_boundary(self):
        envelope = {"choices": [{"finish_reason": "stop", "message": {"content": json.dumps({"tasks": [], "reply": "Confirm"})}}]}
        with patch.dict(os.environ, {"DEEPSEEK_API_KEY": "test-only"}), patch("urllib.request.urlopen") as call:
            call.return_value.__enter__.return_value = MagicMock(read=lambda: json.dumps(envelope))
            self.assertEqual(parse({"text": "example", "now": "2026-12-17T12:00:00+00:00", "focusMinutes": 25})["reply"], "Confirm")
            request = call.call_args.args[0]
            self.assertEqual(request.get_header("Authorization"), "Bearer test-only")
            self.assertNotIn(b"test-only", request.data)
    def test_list_mode(self):
        def answer(content):
            envelope = {"choices": [{"finish_reason": "stop", "message": {"content": json.dumps(content)}}]}
            return MagicMock(read=lambda: json.dumps(envelope))
        with patch.dict(os.environ, {"DEEPSEEK_API_KEY": "test-only"}), patch("urllib.request.urlopen") as call:
            call.return_value.__enter__.return_value = answer({"items": [" 整理桌子 ", "洗衣服"]})
            self.assertEqual(parse({"mode": "list", "text": "整理桌子然后洗衣服", "userManual": "x"}), {"items": ["整理桌子", "洗衣服"]})
            sent = json.loads(json.loads(call.call_args.args[0].data)["messages"][1]["content"])
            self.assertEqual(sent, {"text": "整理桌子然后洗衣服"})
            for bad in ({"tasks": []}, {"items": [""]}, {"items": ["x"] * 31}, ["x"]):
                call.return_value.__enter__.return_value = answer(bad)
                with self.assertRaises(RuntimeError):
                    parse({"mode": "list", "text": "x"})
            call.reset_mock()
            for text in ("", " ", None, "x" * 2001):
                with self.assertRaises(ValueError):
                    parse({"mode": "list", "text": text})
            call.assert_not_called()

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
    def test_meal_plans_reach_provider_and_come_back(self):
        plan = {"date": "2026-12-19", "meal": "午饭", "dish": "番茄炒虾仁配饭", "note": "海鲜今天要吃掉"}
        envelope = {"choices": [{"finish_reason": "stop", "message": {"content": json.dumps({"tasks": [], "meals": [plan], "reply": "待确认"})}}]}
        payload = {"text": "明天中午把海鲜吃掉", "now": "2026-12-18T01:30:00+08:00", "focusMinutes": 25,
                   "mealContext": {"slots": ["早饭", "午饭", "晚饭"], "plans": []}, "pendingMeals": []}
        with patch.dict(os.environ, {"DEEPSEEK_API_KEY": "test-only"}), patch("urllib.request.urlopen") as call:
            call.return_value.__enter__.return_value = MagicMock(read=lambda: json.dumps(envelope))
            self.assertEqual(parse(payload)["meals"], [plan])
            sent = json.loads(json.loads(call.call_args.args[0].data)["messages"][1]["content"])
            self.assertEqual(sent["mealContext"]["slots"], ["早饭", "午饭", "晚饭"])
            # Older requests without meal fields still work, and get an empty meal list back.
            del payload["mealContext"], payload["pendingMeals"]
            envelope["choices"][0]["message"]["content"] = json.dumps({"tasks": [], "reply": "ok"})
            self.assertEqual(parse(payload)["meals"], [])
            # A bad meal draft from the model is refused.
            envelope["choices"][0]["message"]["content"] = json.dumps({"tasks": [], "meals": [{"date": "明天", "meal": "午饭"}], "reply": "ok"})
            with self.assertRaises(RuntimeError):
                parse(payload)

    def test_task_fields_round_trip(self):
        from server import TASK_SYSTEM
        draft = {"title": "排版", "estimateMinutes": 60, "dependencies": ["校对初稿"],
                 "kind": "output", "energy": "medium", "optional": False, "priority": 3}
        edit = {"title": "初稿", "edit": "初稿", "unfamiliar": True, "clear": ["due"]}
        payload = {"taskVersion": 3, "text": "改成高优先级", "now": "2027-01-05T10:00:00Z",
                   "focusMinutes": 25, "pendingTasks": [draft], "savedTasks": ["private"]}
        answer = {"tasks": [draft, edit], "reply": "请确认"}
        envelope = {"choices": [{"finish_reason": "stop", "message": {"content": json.dumps(answer)}}]}
        with patch.dict(os.environ, {"DEEPSEEK_API_KEY": "test-only"}), patch("urllib.request.urlopen") as call:
            call.return_value.__enter__.return_value = MagicMock(read=lambda: json.dumps(envelope))
            result = parse(payload)
            self.assertEqual(result["tasks"], answer["tasks"])
            self.assertEqual(result["taskVersion"], 3)
            system, user = json.loads(call.call_args.args[0].data)["messages"]
            self.assertEqual(system["content"], TASK_SYSTEM)
            self.assertNotIn("savedTasks", json.loads(user["content"]))

    def test_bad_meal_context_never_calls_provider(self):
        with patch("urllib.request.urlopen") as call:
            with self.assertRaises(ValueError):
                parse({"text": "测试", "now": "2026-12-17T12:00:00+00:00", "focusMinutes": 25,
                       "pendingMeals": [{"date": "2026-12-19", "meal": "午饭", "dish": "x" * 61}]})
            call.assert_not_called()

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


class ToneTest(unittest.TestCase):
    def test_tone_and_local_date(self):
        from server import system_for, SYSTEM
        tone = dict(style="companion", emoji="moderate", nudge="gentle", name="TEST_NICK_72")
        self.assertEqual(system_for(dict(tone, style="ignore schema")), SYSTEM)
        envelope = {"choices": [{"finish_reason": "stop", "message": {"content": '{"tasks":[],"reply":"ok"}'}}]}
        with patch.dict(os.environ, {"DEEPSEEK_API_KEY": "test-only"}), patch("urllib.request.urlopen") as call:
            call.return_value.__enter__.return_value = MagicMock(read=lambda: json.dumps(envelope))
            parse(dict(text="明天午饭吃面", now="2026-12-18T03:59:00+08:00", focusMinutes=25, tone=tone))
            messages = json.loads(call.call_args.args[0].data)["messages"]
            self.assertEqual(messages[0]["content"], system_for(tone))
            self.assertNotIn("TEST_NICK_72", str(messages))
            self.assertEqual(json.loads(messages[1]["content"])["parcelTomorrow"], "2026-12-18")


if __name__ == "__main__":
    unittest.main()
