import copy
from datetime import datetime, timedelta
from http.client import IncompleteRead
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import MagicMock, patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "backend"))

import desktop_bridge
import school_grades
import school_submit
import school_tasks as app
from school_timetable import load_timetable, read_timetable
from task_records import published_grade, task_metadata
from task_report import translate_lines


NOW = datetime(2026, 11, 11, 12, tzinfo=app.TZ)
MONTH_START = NOW.replace(day=1, hour=0)


class DynamicGradeTests(unittest.TestCase):
    def test_category_history_keeps_latest_daily_observation_per_term_and_category(self):
        def sample(term, minute, score):
            return {"semester_id": term, "checked_at": (NOW + timedelta(minutes=minute)).isoformat(),
                    "courses": [{"id": "a", "categories": [{"name": "Exam", "score": score,
                                 "children": [{"name": "Final", "score": 0}]}]}]}
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            early, late = sample("t", 0, 60), sample("t", 10, 72)
            school_grades.retain_category_history(root, early, late)
            school_grades.retain_category_history(root, late, early)
            school_grades.retain_category_history(root, sample("t", 1440, None), sample("next", 1440, 95))
            history = school_grades.category_history(root, "t")
            self.assertEqual([x["score"] for x in history], [72, 0, 0])
            self.assertEqual(len(school_grades.category_history(root, "next")), 2)

    def test_school_ranges_and_grade_categories(self):
        client = MagicMock()
        prefix = school_grades.API
        mappings = [{
            "scoresMappingId": 1, "isUseGpa": True, "scoreMappingConfigs": [
                {"displayName": "B", "minValue": 0, "maxValue": 90, "isContainMin": True, "gpa": 3},
                {"displayName": "A", "minValue": 90, "maxValue": 100,
                 "isContainMin": True, "isContainMax": True, "gpa": 4},
            ],
        }]
        numeric = {"classId": 1, "subjectId": 2, "subjectName": "数学", "subjectEName": "Math",
                   "scoreType": 1, "subjectScore": 89.96, "subjectTotalScore": 100, "scoreMappingId": 1, "isInGrade": True}
        responses = {
            "GetStuSemesterDynamicScore": {"scoreMappingList": mappings, "studentSemesterDynamicScoreBasicDtos": [
                numeric, dict(numeric, classId=2, isInGrade=False),
                {"classId": 3, "subjectId": 4, "scoreType": 2, "levelString": "Pass"},
            ]},
            "GetGpa": 0, "ListGpaSettings": {"useDynamicGPA": True}, "IsStudentSemesterScoreStorage": True,
            "GetDynamicScoreDetail": {"evaluationProjectList": [
                {"evaluationProjectName": "Quiz", "proportion": 25, "score": 0},
                {"evaluationProjectName": "Project", "proportion": 75, "score": 0, "scoreIsNull": True},
            ]},
        }
        client.get.side_effect = lambda path, **kwargs: copy.deepcopy(responses[path.removeprefix(prefix)])
        result = school_grades.semester_summary(client, "term", NOW)
        self.assertEqual(result["gpa"], 0)
        self.assertFalse(result["archived"])
        enrolled, excluded, level = result["courses"]
        self.assertEqual((enrolled["level"], enrolled["points"]), ("A", 4))
        self.assertEqual((excluded["level"], excluded["points"]), ("A", None))
        self.assertEqual((level["level"], level["percent"]), ("Pass", None))
        rows = school_grades.course_categories(client, "term", enrolled)
        self.assertEqual([(r["weight"], r["score"]) for r in rows], [(25, 0), (75, None)])
        client.get.assert_called_with(prefix + "GetDynamicScoreDetail", semesterId="term", classId=1, subjectId=2)


class FakeClient:
    def __init__(self, rows=None):
        self.rows = rows if rows is not None else [{"id": "task/1", "name": "练习", "subjectName": "数学", "beginTime": "2026-11-11T10:00:00", "endTime": "2026-11-12T16:00:00", "finishState": 2}]
        self.fail_detail = False
        self.detail = {"content": "<p>完成第 5 页第 1—4 题。</p>", "learningTaskDocuments": []}
        self.detail_requests = []

    def get(self, path, **params):
        if path.endswith("GetSchoolSemesters"):
            return [{"id": "s1", "isNow": True, "startDate": "2026-09-01", "endDate": "2027-01-31"}]
        if path.endswith("GetGpa"):
            return 3.89
        if path.endswith("GetStuSemesterDynamicScore"):
            return {"studentSemesterDynamicScoreBasicDtos": [{"classId": 1, "subjectId": 2,
                "subjectName": "Math", "scoreType": 1, "subjectScore": 0, "subjectTotalScore": 100}]}
        if path.endswith("ListGpaSettings"):
            return {"useDynamicGPA": True}
        if path.endswith("IsStudentSemesterScoreStorage"):
            return False
        if path.endswith("GetDynamicScoreDetail"):
            return {"evaluationProjectList": []}
        if path.endswith("GetList"):
            size = params["pageSize"]
            start = (params["pageIndex"] - 1) * size
            return {"list": copy.deepcopy(self.rows[start:start + size]), "totalCount": len(self.rows)}
        self.detail_requests.append(params["learningTaskId"])
        if self.fail_detail:
            raise app.LoginRequired("expired")
        return copy.deepcopy(self.detail)

    def download(self, url, target):
        raise app.SyncError("测试下载失败")


class AutomaticRefreshTests(unittest.TestCase):
    def setUp(self):
        self.root = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.enterContext(patch.object(app, "ROOT", self.root))
        self.enterContext(patch.object(app, "AttachmentWorker"))
        self.events = self.enterContext(patch.object(desktop_bridge, "emit"))
        self.clock = self.enterContext(patch.object(desktop_bridge, "datetime", wraps=datetime))
        self.clock.now.return_value = NOW
        self.client = FakeClient()
        self.enterContext(patch.object(app, "check_with_login", side_effect=lambda read, *_: read(self.client)))
        self.enterContext(patch.object(desktop_bridge, "read_timetable", side_effect=lambda _, now: {
            "checked_at": now.isoformat(), "start_day": desktop_bridge.week_start(now.date()).isoformat(),
            "end_day": (now.date() + timedelta(days=7)).isoformat(), "courses": []}))
        self.service = desktop_bridge.DesktopBackend()
        self.service.next_check = float("inf")

    def poll(self, seconds, focus="", automatic=True):
        self.clock.now.return_value = NOW + timedelta(seconds=seconds)
        self.service.handle({"action": "poll", "automatic": automatic, "focus": focus})
        return self.events.call_args.kwargs["operation"]

    def test_sleep_focus_and_automatic_switch(self):
        self.assertEqual(self.poll(0, "grades", False), "poll")
        self.assertEqual(self.poll(0), "timetable")
        self.assertEqual(self.poll(0), "grades")
        self.assertEqual(self.poll(59, "grades"), "poll")
        self.assertEqual(self.poll(60, "grades"), "grades")
        self.assertEqual(self.poll(60, "timetable"), "timetable")
        self.assertEqual(self.poll(359), "poll")
        self.assertEqual(self.poll(360), "timetable")
        self.assertEqual(self.poll(960), "timetable")
        self.assertEqual(self.poll(960), "grades")
        self.assertEqual(self.poll(961), "poll")
        # The wall clock advances even if the process was asleep the whole time.
        self.assertEqual(self.poll(36000, "grades"), "grades")
        self.assertEqual(self.poll(36000), "timetable")
        self.assertEqual(self.poll(37800), "timetable")
        self.assertEqual(self.poll(37801), "poll")
        self.assertEqual(self.poll(39600, "grades"), "grades")

    def test_score_change_advances_dynamic_refresh(self):
        self.assertEqual(self.poll(0, "grades"), "grades")
        self.assertEqual(self.poll(0), "timetable")
        app.save_json(self.root / "data/state.json", {"semester_id": "s1", "tasks": {
            "new": {"last_seen": (NOW + timedelta(seconds=10)).isoformat(),
                    "task": {"subject": "Test", "title": "Quiz", "grade": {"score": "7", "total": "8"}}}}})
        self.assertEqual(self.poll(10), "poll")
        self.assertEqual(self.poll(60), "grades")
        self.assertEqual(self.poll(120), "poll")

    def test_interrupted_categories_preserve_cache_and_back_off(self):
        self.assertEqual(self.poll(0, "grades"), "grades")
        self.assertEqual(self.poll(0), "timetable")
        cache = self.root / desktop_bridge.DYNAMIC_FILE
        before = cache.read_bytes()
        with patch.object(desktop_bridge, "course_categories", side_effect=app.TemporarySyncError("offline")):
            self.assertEqual(self.poll(65, "grades"), "grades")
        self.assertEqual(cache.read_bytes(), before)
        self.assertEqual(self.poll(130, "grades"), "poll")
        self.service.next_grades = 0
        self.assertEqual(self.poll(131), "grades")
        self.assertNotEqual(cache.read_bytes(), before)
        self.assertIsNone(desktop_bridge.grade_snapshot(self.root, {}, {})["dynamic_issue"])

    def test_login_and_rate_limit_apply_to_focused_checks(self):
        with patch.object(app, "session_stamp", return_value=1), \
                patch.object(app, "check_with_login", side_effect=app.LoginRequired("expired")):
            self.assertEqual(self.poll(0, "grades"), "grades")
            self.assertFalse(self.service.grades_due(NOW, True))
        with patch.object(app, "session_stamp", return_value=2), \
                patch.object(app, "check_with_login", side_effect=app.RateLimited(120)):
            self.assertEqual(self.poll(1, "grades"), "grades")
            self.assertEqual(self.poll(2, "timetable"), "poll")
            self.assertEqual(self.poll(3, "grades"), "poll")

    def test_category_rate_limit_stops_next_batch(self):
        summary = {"semester_id": "s1", "courses": [{"id": str(i)} for i in range(7)]}
        with patch.object(desktop_bridge, "semester_summary", return_value=summary), \
                patch.object(desktop_bridge, "course_categories", side_effect=app.RateLimited(90)) as reads:
            self.assertEqual(self.poll(0, "grades"), "grades")
            self.assertLessEqual(reads.call_count, 3)
            self.assertGreater(self.service.rate_limit_until, app.time.monotonic())
            self.assertFalse((self.root / desktop_bridge.DYNAMIC_FILE).exists())


class SyncTests(unittest.TestCase):
    def test_grades_progress_reports_task_list_and_category_matching(self):
        client = FakeClient([dict(id="a", scoreType=1, totalScore=10, learningTaskState=3)])
        with tempfile.TemporaryDirectory() as tmp, patch.object(app, "ROOT", Path(tmp)), \
                patch.object(app, "AttachmentWorker"), patch.object(desktop_bridge, "emit") as events, \
                patch.object(desktop_bridge, "attach_projects"), \
                patch.object(app, "check_with_login", side_effect=lambda read: read(client)), \
                patch.object(desktop_bridge, "datetime") as clock:
            clock.now.return_value = NOW
            desktop_bridge.DesktopBackend().handle({"action": "grades"})
            self.assertEqual([call.kwargs["stage"] for call in events.call_args_list
                              if call.args[0] == "grade-progress"], ["records", "projects"])
            self.assertEqual(events.call_args_list[-1].args[0], "finished")
            self.assertIsNone(events.call_args_list[-1].kwargs["error"])

    def test_slow_automatic_refresh_leaves_time_for_manual_actions(self):
        with patch.object(app, "AttachmentWorker"), patch.object(desktop_bridge, "emit"):
            service = desktop_bridge.DesktopBackend()
            with patch.object(service.session, "run"), patch.object(app.time, "monotonic", side_effect=[100, 170]):
                service.synchronize(NOW, manual=False)
            self.assertEqual(service.next_check, 182)
            with patch.object(service.session, "run"), patch.object(app.time, "monotonic", side_effect=[200, 205]):
                service.synchronize(NOW, manual=False)
            self.assertEqual(service.next_check, 260)

    def test_ungraded_excludes_exempt_graded_hidden_scores_and_other_terms(self):
        item = dict(subjectName="Lab", name="Task", scoreType=1, totalScore="12",
                    learningTaskState=3, score=7, beginTime="2026-10-02")
        variants = [{}, {"learningTaskState": 2}, {"learningTaskState": 5},
                    {"isSynchroToMobiled": True}, {"learningTaskState": 4},
                    {"isExempt": True}, {"finishState": "6"}, {"totalScore": 0},
                    {"scoreType": 0}, {"beginTime": "2026-08-10"}]
        client = FakeClient([{**item, **change, "id": str(i)} for i, change in enumerate(variants)])
        result = desktop_bridge.semester_grades(client, NOW)
        self.assertEqual([r["id"] for r in result["ungraded"]], ["0", "1", "2"])
        self.assertTrue(all("score" not in r and r["maximum"] == 12 for r in result["ungraded"]))
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            with patch.object(client, "get", return_value={"evaProjects": [{"name": "Project"}]}):
                desktop_bridge.attach_projects(client, root, result)
            self.assertEqual(result["ungraded"][0]["project"], "Project")
            app.save_json(root / desktop_bridge.GRADE_FILE, result)
            task = {"subject": "Lab", "title": "Task", "grade": {"score": "0", "total": "12"}}
            state = {"semester_id": "s1", "tasks": {"0": {"task": task,
                     "last_seen": (NOW + timedelta(minutes=1)).isoformat()}}}
            book = desktop_bridge.grade_snapshot(root, state, {})
            self.assertEqual([row["id"] for row in book["ungraded"]], ["1", "2"])
            self.assertIn("0", [row["id"] for row in book["records"]])

    def test_semester_grades_read_published_list_rows_only(self):
        grade = {"isSynchroToMobiled": True, "scoreType": 1, "score": 0, "totalScore": 50}
        client = FakeClient([
            {"id": "a", "name": "Quiz", "subjectName": "Math", "beginTime": "2026-09-12", **grade},
            {"id": "b", "name": "Hidden", "subjectName": "Math", "beginTime": "2026-10-15",
             **{**grade, "isSynchroToMobiled": False}},
            {"id": "c", "name": "Level", "subjectName": "Math", "beginTime": "2026-10-16",
             "isSynchroToMobiled": True, "scoreType": 2, "levelString": "A"},
            {"id": "d", "name": "Exam", "subjectName": "Math", "typeName": "Exam",
             "isSynchroToMobiled": True, "scoreType": 1, "score": None, "content": "Not a grade field"},
            {"id": "e", "name": "Out of term", "subjectName": "Math", "beginTime": "2026-08-01", **grade},
        ])
        snapshot = desktop_bridge.semester_grades(client, NOW)
        self.assertEqual(snapshot["start_day"], "2026-09-01")
        self.assertEqual([(r["id"], r.get("score"), r.get("level")) for r in snapshot["records"]],
                         [("a", "0", None), ("c", None, "A"), ("d", None, None)])
        self.assertEqual(snapshot["source_published_count"], 3)
        self.assertEqual(snapshot["records"][-1]["category"], "Exam")
        self.assertNotIn("content", snapshot["records"][-1])
        self.assertEqual(client.detail_requests, [])

    def test_grade_sync_shares_published_gpa_with_widget_and_retains_zero(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            client = FakeClient()
            with (patch.object(app, "ROOT", root), patch.object(app, "AttachmentWorker"),
                  patch.object(desktop_bridge, "emit"),
                  patch.object(desktop_bridge, "datetime") as clock,
                  patch.object(app, "check_with_login", side_effect=lambda read: read(client)),
                  patch.object(client, "get", wraps=client.get) as requests):
                clock.now.return_value = NOW
                desktop_bridge.DesktopBackend().handle({"action": "grades"})
            result = desktop_bridge.grade_snapshot(root, {}, {})
            self.assertEqual(result["school_gpa"], "3.89")
            self.assertEqual(result["dynamic"]["gpa"], 3.89)
            self.assertEqual(result["dynamic"]["courses"][0]["percent"], 0)
            names = [call.args[0].split("/")[-1] for call in requests.call_args_list]
            self.assertEqual(names.count("GetGpa"), 1)
            self.assertEqual(names.count("GetStuSemesterDynamicScore"), 1)
            self.assertIsNone(result["sync_issue"])

    def test_failed_grade_sync_preserves_prior_results_and_records_failure(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            prior = desktop_bridge.semester_grades(FakeClient(), NOW)
            app.save_json(root / desktop_bridge.GRADE_FILE, prior)
            with (patch.object(app, "ROOT", root), patch.object(app, "AttachmentWorker"),
                  patch.object(desktop_bridge, "emit"), patch.object(app, "check_with_login",
                          side_effect=app.TemporarySyncError("HTTPS unavailable"))):
                desktop_bridge.DesktopBackend().handle({"action": "grades"})
            self.assertEqual(app.load_json(root / desktop_bridge.GRADE_FILE, None), prior)
            result = desktop_bridge.grade_snapshot(root, {}, {})
            self.assertEqual(result["sync_issue"], "HTTPS unavailable")
            self.assertTrue(result["last_attempt_at"])
            self.assertFalse((root / "data/state.json").exists())
            self.assertFalse((root / "data/tasks").exists())

    def test_grade_sync_in_new_term_is_visible_before_task_sync(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            client = FakeClient([{"id": "current", "name": "Quiz", "subjectName": "Math",
                "beginTime": "2026-10-01", "isSynchroToMobiled": True, "scoreType": 1, "score": 30, "totalScore": 40}])
            app.save_json(root / desktop_bridge.GRADE_FILE, desktop_bridge.semester_grades(client, NOW))
            state = {"semester_id": "s0", "last_success": (NOW - timedelta(days=1)).isoformat(),
                     "tasks": {"old": {"task": {"subject":"Math", "title":"Legacy", "grade":{"score":"14", "total":"20"}}}}}
            book = desktop_bridge.grade_snapshot(root, state, {})
            self.assertEqual(book["semester_id"], "s1")
            self.assertEqual([r["id"] for r in book["records"]], ["current"])

    def test_grade_book_merges_newer_local_changes_with_imported_history(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            grade = {"id": "a", "course": "Math", "title": "Quiz", "day": "2026-10-01",
                     "category": "", "exempt": False, "score": "48", "total": "50"}
            book = {"semester_id": "s1", "start_day": "2026-09-01", "end_day": "2027-01-31",
                    "checked_at": NOW.isoformat(), "records": [grade]}
            app.save_json(root / desktop_bridge.GRADE_FILE, book)
            task = {"subject": "Math", "title": "Quiz", "published": "2026-10-01",
                    "grade": {"score": "50", "total": "50"}}
            state = {"semester_id": "s1", "tasks": {"a": {
                "task": task, "last_seen": (NOW - timedelta(days=1)).isoformat()}}}
            current = lambda: desktop_bridge.grade_snapshot(root, state, {})["records"]
            self.assertEqual([r["score"] for r in current()], ["48"])
            state["tasks"]["a"]["last_seen"] = (NOW + timedelta(minutes=1)).isoformat()
            self.assertEqual([r["score"] for r in current()], ["50"])
            task["grade"] = None
            self.assertEqual(current(), [])

    def test_new_install_saves_browser_session_only_after_successful_verification(self):
        cookies = [
            {"name": "SessionId", "value": "test-session", "domain": "naisstu.schoolis.cn"},
            {"name": "Other", "value": "discard", "domain": "example.invalid"},
        ]
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            auth = root / ".private/session.json"
            with (patch.object(app, "ROOT", root), patch.object(app, "AUTH", auth),
                  patch.object(app, "get_semester") as verify):
                verify.side_effect = app.LoginRequired("需要登录")
                with self.assertRaises(app.LoginRequired):
                    app.accept_browser_session(cookies)
                self.assertFalse(auth.exists())
                verify.side_effect = None
                app.accept_browser_session(cookies)
            saved = app.load_json(auth, {})
            self.assertEqual([cookie["name"] for cookie in saved["cookies"]], ["SessionId"])
            self.assertEqual(auth.stat().st_mode & 0o777, 0o600)

    def test_translated_text_drops_tokenizer_markers_and_keeps_real_underscores(self):
        cases = (
            ("zh-en", "请上传 task_4.pdf 并完成第 4 题。", "▁Upload task_4.pdf▁and complete question 4.",
             "Upload task_4.pdf and complete question 4."),
            ("en-zh", "Upload task_4.pdf and complete question 4.", "▁请上传 task_4.pdf▁并完成第 4 题。",
             "请上传 task_4.pdf 并完成第 4 题。"),
        )
        for direction, source, decoded, expected in cases:
            with self.subTest(direction=direction), tempfile.TemporaryDirectory() as directory:
                tokenizer, translator = MagicMock(), MagicMock()
                tokenizer.decode.return_value = decoded
                translator.translate_batch.return_value = [MagicMock(hypotheses=[["token"]])]
                with patch("task_report.load_translator", return_value=(tokenizer, translator)):
                    lines, translated = translate_lines(Path(directory) / direction, (source,))
                self.assertTrue(translated)
                self.assertEqual(lines, (expected,))

    def test_timetable_uses_beijing_weeks_and_keeps_only_real_class_times(self):
        math = {"scheduleType": 3, "name": "Advanced Math", "beginTime": "2026-11-11T00:00:00Z",
                "endTime": "2026-11-11T00:45:00Z", "playgroundName": "205",
                "teacherList": [{"name": "教师 A"}, {"name": "教师 A"}]}
        client = MagicMock()
        client._json_request.return_value = {
            "state": 0, "data": [
                math, dict(math), dict(math, scheduleType=2, name="校历"),
                dict(math, scheduleType=4, name="临时课", beginTime="2026-11-16T09:00:00",
                     endTime="2026-11-16T09:45:00"),
            ]
        }
        timetable = read_timetable(client, NOW)
        self.assertEqual((timetable["start_day"], timetable["end_day"]), ("2026-11-09", "2026-11-22"))
        client._json_request.assert_called_once_with(
            "/api/Schedule/ListScheduleByParent", {},
            body={"beginTime": "2026-11-09", "endTime": "2026-11-22"}, referer=app.BASE + "/Home",
            retry_read=True)
        math, temporary = timetable["courses"]
        self.assertEqual((math["title"], math["start_at"], math["teacher"], math["room"]),
                         ("进阶数学", "2026-11-11T08:00:00+08:00", "教师 A", "205"))
        self.assertTrue(temporary["temporary"])

        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            app.save_json(root / "data/timetable.json", timetable)
            english = desktop_bridge.snapshot(root, root / "zh-en")["timetable"]
            chinese = desktop_bridge.snapshot(root, root / "en-zh")["timetable"]
            self.assertEqual(english["courses"][0]["title"], "Advanced Math")
            self.assertEqual(chinese["courses"][0]["title"], "进阶数学")

    def test_desktop_reads_legacy_and_native_daily_records(self):
        with tempfile.TemporaryDirectory() as tmp:
            root, client = Path(tmp), FakeClient()
            app.sync(client, root, NOW)
            before = (root / "reports/latest.html").read_bytes()
            task = desktop_bridge.snapshot(root)["tasks"][0]
            self.assertEqual(task["assigned_day"], "2026-11-11")
            self.assertIn("完成第 5 页第 1—4 题", task["brief"])
            self.assertTrue(task["pending"])

            client.rows[0].update(learningTaskState=4, finishState=1, scoreType=1, score=0,
                                  totalScore=10, isSynchroToMobiled=1)
            app.sync(client, root, NOW.replace(minute=1), write_html=False)
            self.assertEqual((root / "reports/latest.html").read_bytes(), before)
            self.assertEqual(len(list((root / "data/report-days").glob("*.json"))), 1)
            task = desktop_bridge.snapshot(root)["tasks"][0]
            self.assertEqual(task["grade"], "0 / 10")
            self.assertEqual(task["status"], "已批改")
            self.assertEqual(task["submission_bucket"], "submitted")
            self.assertFalse(task["pending"])

    def test_initial_dedup_update_and_new(self):
        with tempfile.TemporaryDirectory() as tmp:
            root, client = Path(tmp), FakeClient()
            now = NOW
            first = app.sync(client, root, now)
            self.assertEqual(first["changes"], 1)
            self.assertTrue(first["initial"])
            day_report = Path(first["report"])
            self.assertEqual(day_report.name, "学校任务-2026-11-11.html")
            self.assertIn("完成第 5 页第 1—4 题", day_report.read_text())
            self.assertEqual(app.sync(client, root, now.replace(minute=15))["changes"], 0)
            self.assertIn("完成第 5 页第 1—4 题", day_report.read_text())
            self.assertEqual(client.detail_requests, ["task/1"])
            client.detail["content"] = "更正为完成第 6 页。"
            client.rows[0]["syncTime"] = "2026-11-11T12:01:00"
            self.assertEqual(app.sync(client, root, now)["changes"], 1)
            self.assertIn("更正为完成第 6 页", day_report.read_text())
            client.rows.append(dict(client.rows[0], id="second"))
            self.assertEqual(app.sync(client, root, now)["changes"], 1)
            self.assertEqual(day_report.read_text().count('<details class="task"'), 2)
            self.assertEqual(list((root / "reports").glob("学校任务-*.html")), [day_report])
            next_day = app.sync(client, root, now.replace(day=12))
            self.assertEqual(next_day["changes"], 0)
            self.assertIn('data-age="1" hidden', Path(next_day["report"]).read_text())
            self.assertIn("今天没有布置作业", Path(next_day["report"]).read_text())
            self.assertEqual(day_report.read_text().count('<details class="task"'), 2)

    def test_failed_run_preserves_checkpoint_and_report(self):
        with tempfile.TemporaryDirectory() as tmp:
            root, client = Path(tmp), FakeClient()
            app.sync(client, root, NOW)
            before = (root / "data/state.json").read_bytes()
            report = (root / "reports/latest.html").read_bytes()
            client.fail_detail = True
            client.rows[0]["name"] = "任务更新"
            with self.assertRaises(app.LoginRequired):
                app.sync(client, root, NOW)
            self.assertEqual(before, (root / "data/state.json").read_bytes())
            self.assertEqual(report, (root / "reports/latest.html").read_bytes())

    def test_pagination_and_duplicate_page_failure(self):
        rows = [{"id": str(x), "beginTime": "2026-11-01T00:00:00"} for x in range(205)]
        self.assertEqual(len(app.collect_list(FakeClient(rows), MONTH_START)[1]), 205)
        rows[-1]["id"] = "0"
        with self.assertRaises(app.SyncError):
            app.collect_list(FakeClient(rows), MONTH_START)

    def test_large_list_pages_and_portal_size_fallback(self):
        rows = [{"id": str(i)} for i in range(419)]
        client = FakeClient(rows)
        with patch.object(client, "get", wraps=client.get) as requests:
            self.assertEqual(app.collect_term_rows(client, {"id": "s1"}, "2026-09-01", "2027-01-01"), rows)
            self.assertEqual(requests.call_count, 7)
        original = client.get
        def capped(path, **params):
            params["pageSize"] = min(12, params["pageSize"])
            return original(path, **params)
        with patch.object(client, "get", side_effect=capped):
            self.assertEqual(app.collect_term_rows(client, {"id": "s1"}, "2026-09-01", "2027-01-01"), rows)

    def test_partial_page_is_not_success(self):
        client = FakeClient()
        original = client.get
        def get(path, **params):
            result = original(path, **params)
            if path.endswith("GetList"):
                result["totalCount"] = 1000
            return result
        client.get = get
        with self.assertRaises(app.SyncError):
            app.collect_list(client, MONTH_START)

    def test_download_retry_and_safe_paths(self):
        with tempfile.TemporaryDirectory() as tmp:
            root, client = Path(tmp), FakeClient()
            client.detail["learningTaskDocuments"] = [{"name": "../../outside.pdf", "url": "https://cdn.schoolis.cn/a.pdf"}]
            self.assertEqual(app.sync(client, root, NOW)["warnings"], 1)
            self.assertEqual(app.sync(client, root, NOW)["warnings"], 1)
            self.assertFalse((root / "outside.pdf").exists())
            self.assertNotIn("/", app.safe_name("../../outside.pdf"))

    def test_existing_download_keeps_original_name_in_daily_report(self):
        with tempfile.TemporaryDirectory() as tmp:
            root, client = Path(tmp), FakeClient()
            client.detail["learningTaskDocuments"] = [{"name": "Unit 3 (练习).pdf", "url": "https://cdn.schoolis.cn/a.pdf"}]
            task = app.normalize(client.rows[0], client.detail)
            item = task["attachments"][0]
            folder = root / "data/tasks" / app.fingerprint(task["id"])[:24]
            folder.mkdir(parents=True)
            legacy = folder / (app.fingerprint(item)[:12] + "-" + app.safe_name(item["name"]))
            legacy.write_bytes(b"existing download")
            result = app.sync(client, root, NOW)
            self.assertEqual(result["downloaded"], 1)
            local = next(folder.glob("文件/*/*.pdf"))
            self.assertEqual(local.name, item["name"])
            self.assertEqual(local.read_bytes(), b"existing download")
            self.assertIn("Unit%203%20%28", Path(result["report"]).read_text())

    def test_watcher_publishes_link_before_file_download(self):
        with tempfile.TemporaryDirectory() as tmp:
            root, client = Path(tmp), FakeClient()
            client.detail["learningTaskDocuments"] = [
                {"name": "Homework.pdf", "url": "https://cdn.schoolis.cn/homework.pdf"}]
            worker = MagicMock()
            worker.submit.return_value = ("下载中", None)
            result = app.sync(client, root, NOW, downloads_worker=worker)
            worker.submit.assert_called_once()
            self.assertEqual((result["links"], result["downloaded"], result["warnings"]), (1, 0, 0))
            self.assertIn('href="https://cdn.schoolis.cn/homework.pdf"', Path(result["report"]).read_text())

    def test_auth_and_unknown_response_fail_closed(self):
        with self.assertRaises(app.LoginRequired):
            with self.assertRaises(app.LoginRequired):
                app.unwrap({"state": 1010088, "data": ""})
            app.unwrap({"state": 999901, "data": ""})
        with self.assertRaisesRegex(app.SyncError, "权限"):
            app.unwrap({"state": 999902, "data": ""})
        for response in ({"list": []}, {"state": 12}, []):
            with self.assertRaises(app.SyncError):
                app.unwrap(response)

    def test_auto_login_stops_when_school_asks_for_verification(self):
        client = app.Client(fresh=True)
        with patch.object(client, "_json_request", return_value={"state": 0, "data": "verification image"}) as request:
            with self.assertRaises(app.LoginRequired):
                client.sign_in(app.school_credential("example", "Example123"))
        request.assert_called_once_with("/api/MemberShip/GetStudentCaptchaForLogin", {}, referer=app.LOGIN_URL)

    def test_check_retries_once_with_new_session_and_saves_it(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            auth = root / ".private/session.json"
            settings = auth.with_name("auto-login.json")
            app.save_json(auth, {"cookies": []})
            app.save_json(settings, {"enabled": True})
            old_client = app.Client(auth)
            fresh_client = app.Client(fresh=True)
            cookie = {"name": "SessionId", "value": "example", "domain": "naisstu.schoolis.cn"}
            credential = app.school_credential("example", "Example123")
            with (patch.object(app, "ROOT", root),
                  patch.object(app, "AUTH", auth),
                  patch.object(app, "AUTO_LOGIN", settings),
                  patch.object(app, "read_credential", return_value=credential),
                  patch.object(app, "new_school_session", return_value=fresh_client) as sign_in,
                  patch.object(fresh_client, "session_cookies", return_value=[cookie]),
                  patch("builtins.print")):
                check = MagicMock(side_effect=[app.LoginRequired("过期"), "同步完成"])
                self.assertEqual(app.check_with_login(check, old_client), "同步完成")
                sign_in.assert_called_once_with(credential)
            self.assertEqual([args.args[0] for args in check.call_args_list], [old_client, fresh_client])
            self.assertEqual(app.load_json(auth, {})["cookies"], [cookie])
            self.assertEqual(auth.stat().st_mode & 0o777, 0o600)

    def test_rejected_credential_is_not_retried_on_later_checks(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            auth = root / ".private/session.json"
            settings = auth.with_name("auto-login.json")
            app.save_json(settings, {"enabled": True})
            with (patch.object(app, "ROOT", root),
                  patch.object(app, "AUTH", auth),
                  patch.object(app, "AUTO_LOGIN", settings),
                  patch.object(app, "read_credential", return_value=app.school_credential("example", "Example123")),
                  patch.object(app, "new_school_session", side_effect=app.CredentialRejected("错误密码")) as sign_in):
                with self.assertRaises(app.CredentialRejected):
                    app.recover_session(None)
                with self.assertRaises(app.LoginRequired):
                    app.recover_session(None)
                sign_in.assert_called_once()
            self.assertFalse(auth.exists())

    def test_html_and_timezones(self):
        self.assertEqual(app.plain("<p>A</p><script>bad()</script><p>B &amp; C</p>"), "A\nB & C")
        self.assertEqual(app.due_date("2026-11-11T00:00:00Z").hour, 8)
        self.assertIsNone(app.due_date("invalid"))

    def test_empty_semester_is_valid_baseline(self):
        with tempfile.TemporaryDirectory() as tmp:
            self.assertEqual(app.sync(FakeClient([]), Path(tmp), NOW)["changes"], 0)

    def test_incomplete_read_retries(self):
        client = app.Client.__new__(app.Client)
        client.opener = MagicMock()
        response = client.opener.open.return_value.__enter__.return_value
        response.url = app.BASE
        response.length = None
        response.read.side_effect = [IncompleteRead(b'{"state":'), b'{"state":0,"data":{"list":[]}}']
        with patch.object(app.time, "sleep"):
            self.assertEqual(client.get("/api/LearningTask/GetList"), {"list": []})
        self.assertEqual(client.opener.open.call_count, 2)

    def test_connection_timeout_is_recoverable_without_retrying_login_post(self):
        client = app.Client(fresh=True)
        with patch.object(client.opener, "open", side_effect=app.urllib.error.URLError(TimeoutError())), \
             patch.object(app.time, "sleep"):
            with self.assertRaisesRegex(app.TemporarySyncError, "响应超时"):
                client.get("/api/LearningTask/GetList")
            self.assertEqual(client.opener.open.call_count, 3)
            client.opener.open.reset_mock()
            with self.assertRaises(app.TemporarySyncError):
                client._json_request("/api/MemberShip/Login", {}, body={})
            client.opener.open.assert_called_once()

    def test_respects_retry_after_without_immediate_requests(self):
        for status in (429, 503):
            with self.subTest(status=status):
                client = app.Client(fresh=True)
                error = app.urllib.error.HTTPError(app.BASE, status, "Retry later", {"Retry-After": "180"}, None)
                with patch.object(client.opener, "open", side_effect=error) as request:
                    with self.assertRaises(app.RateLimited) as caught:
                        client.get("/api/LearningTask/GetList")
                    self.assertEqual(caught.exception.retry_after, 180)
                    with self.assertRaises(app.RateLimited):
                        client.get("/api/LearningTask/GetList")
                    request.assert_called_once()

    def test_exclude_old_tasks_and_extract_links(self):
        with tempfile.TemporaryDirectory() as tmp:
            root, client = Path(tmp), FakeClient()
            client.rows.append(dict(client.rows[0], id="old", beginTime="2026-09-29T12:00:00"))
            client.detail["content"] = '<a href="https://example.com/work.pdf?a=1&amp;b=2">worksheet</a> https://example.com/files.zip'
            result = app.sync(client, root, NOW)
            self.assertEqual(client.detail_requests, ["task/1"])
            self.assertEqual(result["links"], 2)
            self.assertIn('href="https://example.com/work.pdf?a=1&amp;b=2"', (root / "reports/latest.html").read_text())
            client.rows[0]["syncTime"] = "2026-11-11T12:01:00"
            client.detail["publishTime"] = "2026-09-30T23:50:00"
            self.assertEqual(app.sync(client, root, NOW)["tasks"], 1)
            cards = desktop_bridge.snapshot(root)["tasks"]
            self.assertEqual({card["id"] for card in cards}, {"old", "task/1"})
            self.assertTrue(next(card for card in cards if card["id"] == "old")["indexed_only"])

    def test_planner_keeps_active_deadlines_from_the_semester_index(self):
        base = dict(FakeClient().rows[0], beginTime="2026-09-01T10:00:00")
        rows = [dict(base, id="open"), dict(base, id="late", endTime="2026-11-09T14:00:00"),
                dict(base, id="old", endTime="2026-09-30T23:59:59"), dict(base, id="done", finishState=1),
                dict(base, id="closed", isFirstSubmissionClosed=True), dict(base, id="exempt", finishState=6),
                dict(base, id="unknown", finishState=None), dict(base, id="no-due", endTime=None)]
        with tempfile.TemporaryDirectory() as tmp:
            root, client = Path(tmp), FakeClient(rows)
            app.sync(client, root, NOW)
            cards = desktop_bridge.snapshot(root)["tasks"]
            self.assertEqual(client.detail_requests, [])
            self.assertEqual(len(cards), len(rows))
            self.assertTrue(all(card["indexed_only"] for card in cards))
            self.assertEqual({card["id"] for card in cards if card["pending"]}, {"open", "late"})
            self.assertTrue(all(card["status"] == "未提交" for card in cards if card["pending"]))

    def test_previous_month_is_kept(self):
        with tempfile.TemporaryDirectory() as tmp:
            root, client = Path(tmp), FakeClient()
            client.rows.append(dict(client.rows[0], id="last-month", beginTime="2026-10-05T12:00:00"))
            client.detail["publishTime"] = "2026-10-05T12:00:00"
            result = app.sync(client, root, NOW)
            self.assertEqual(sorted(client.detail_requests), ["last-month", "task/1"])
            self.assertEqual(result["tasks"], 2)

    def test_watch_window(self):
        self.assertEqual(app.check_slot(NOW.replace(hour=8, minute=23, second=20)), NOW.replace(hour=8, minute=23))
        self.assertEqual(app.check_slot(NOW.replace(hour=20)), NOW.replace(hour=20))
        self.assertIsNone(app.check_slot(NOW.replace(hour=20, minute=1)))
        self.assertIsNone(app.check_slot(NOW.replace(day=14)))

    def test_watcher_polls_again_after_one_minute(self):
        with tempfile.TemporaryDirectory() as tmp:
            clock = 0
            polls = []

            def sleep(seconds):
                nonlocal clock
                clock += seconds
                if clock >= 65:
                    raise KeyboardInterrupt

            def synchronize(*args, **kwargs):
                polls.append(clock)
                return {"changes": 0, "grades": 0, "report": "测试"}

            with (patch.object(app, "ROOT", Path(tmp)),
                  patch.object(app, "AUTH", Path(tmp) / "test-session"),
                  patch.object(app, "AttachmentWorker"),
                  patch.object(app, "Client", return_value=MagicMock(auth_stamp=None)),
                  patch.object(app, "get_semester") as semester,
                  patch.object(app, "check_slot", return_value=NOW),
                  patch.object(app, "sync", side_effect=synchronize),
                  patch.object(app.time, "monotonic", side_effect=lambda: clock),
                  patch.object(app.time, "sleep", side_effect=sleep),
                  patch("builtins.print")):
                with self.assertRaises(KeyboardInterrupt):
                    app.watch()
            self.assertEqual(polls, [0, 60])
            semester.assert_called_once()

    def test_invalid_timetable_cache_does_not_block_initial_poll(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            cache = root / "data/timetable.json"
            valid = {"checked_at": NOW.isoformat(timespec="seconds"), "start_day": "2026-11-09",
                     "end_day": "2026-11-22", "courses": []}
            for broken in ("{", "[]", "[1]", {**valid, "courses": [{"title": "Math"}]}):
                with self.subTest(broken=broken):
                    if isinstance(broken, str):
                        cache.parent.mkdir(exist_ok=True)
                        cache.write_text(broken)
                    else:
                        app.save_json(cache, broken)
                    with (patch.object(app, "ROOT", root), patch.object(app, "AttachmentWorker"),
                          patch.object(desktop_bridge, "emit")):
                        backend = desktop_bridge.DesktopBackend()
                        with patch.object(backend, "synchronize_timetable") as refresh:
                            backend.handle({"action": "poll", "automatic": True})
                        refresh.assert_called_once()
                    self.assertIsNone(desktop_bridge.snapshot(root)["timetable"])
            app.save_json(cache, valid)
            self.assertEqual(load_timetable(root), valid)

    def test_invalid_latest_report_does_not_block_automatic_sync(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            latest = root / "reports/latest.json"
            latest.parent.mkdir()
            for broken in ("{", "[1]"):
                with (self.subTest(broken=broken), patch.object(app, "ROOT", root),
                      patch.object(desktop_bridge, "emit"), patch.object(app, "AttachmentWorker"),
                      patch.object(desktop_bridge, "datetime", wraps=datetime) as wall_clock):
                    wall_clock.now.return_value = NOW
                    latest.write_text(broken)
                    backend = desktop_bridge.DesktopBackend()
                    backend.next_timetable = float("inf")
                    with patch.object(backend.session, "run", side_effect=lambda now, **kwargs:
                                      app.sync(FakeClient(), root, now, write_html=False)) as refresh:
                        backend.handle({"action": "poll", "automatic": True})
                        refresh.assert_called_once()
                    self.assertTrue(desktop_bridge.snapshot(root)["tasks"])

    def test_desktop_recovers_automatically_and_clears_retry_notice(self):
        with tempfile.TemporaryDirectory() as tmp:
            root, client = Path(tmp), FakeClient()
            app.sync(client, root, NOW, write_html=False)
            report = root / "reports/latest.json"
            before = report.read_bytes()
            clock = 100.0

            def recover(now, **kwargs):
                return app.sync(client, root, now, write_html=False)

            with (patch.object(app, "ROOT", root),
                  patch.object(app.time, "monotonic", side_effect=lambda: clock),
                  patch.object(desktop_bridge, "datetime", wraps=datetime) as wall_clock,
                  patch.object(desktop_bridge, "emit"),
                  patch.object(app, "AttachmentWorker"),
                  patch("builtins.print")):
                wall_clock.now.return_value = NOW
                backend = desktop_bridge.DesktopBackend()
                backend.next_timetable = 1000.0
                with patch.object(backend.session, "run",
                                  side_effect=[app.TemporarySyncError("学校接口响应超时。")]) as request:
                    backend.handle({"action": "poll", "automatic": True})
                    clock += 14
                    backend.handle({"action": "poll", "automatic": True})
                    request.assert_called_once()
                self.assertEqual(report.read_bytes(), before)
                self.assertIsNotNone(desktop_bridge.snapshot(root)["retry_at"])
                self.assertEqual(backend.next_check, 115.0)

                clock += 1
                wall_clock.now.return_value = NOW + timedelta(seconds=15)
                with patch.object(backend.session, "run", side_effect=recover) as request:
                    backend.handle({"action": "poll", "automatic": False})
                    request.assert_not_called()
                    backend.handle({"action": "poll", "automatic": True})
                    request.assert_called_once()

            result = desktop_bridge.snapshot(root)
            self.assertIsNone(result["sync_error"])
            self.assertIsNone(result["retry_at"])
            self.assertNotEqual(report.read_bytes(), before)

    def test_detail_only_edit_is_seen_after_cache_window(self):
        with tempfile.TemporaryDirectory() as tmp:
            root, client = Path(tmp), FakeClient()
            app.sync(client, root, NOW)
            client.detail["content"] = "做第 7 题。"
            self.assertEqual(app.sync(client, root, NOW.replace(minute=1))["changes"], 0)
            result = app.sync(client, root, NOW.replace(minute=31))
            self.assertEqual(result["changes"], 1)
            self.assertIn("做第 7 题", Path(result["report"]).read_text())

    def test_expired_details_rotate_but_changed_rows_do_not_wait(self):
        with tempfile.TemporaryDirectory() as tmp:
            root, client = Path(tmp), FakeClient()
            client.rows = [dict(client.rows[0], id=str(i)) for i in range(app.DETAIL_BATCH + 3)]
            app.sync(client, root, NOW, write_html=False)
            client.detail_requests.clear()
            client.rows[-1]["name"] = "changed"
            client.rows.append(dict(client.rows[0], id="new"))
            app.sync(client, root, NOW + timedelta(minutes=31), write_html=False)
            self.assertEqual(len(client.detail_requests), app.DETAIL_BATCH + 2)
            self.assertIn(client.rows[-2]["id"], client.detail_requests)
            self.assertIn("new", client.detail_requests)
            app.sync(client, root, NOW + timedelta(minutes=32), write_html=False)
            self.assertCountEqual(client.detail_requests, [row["id"] for row in client.rows])

    def test_failed_detail_is_retried_before_its_cache_expires(self):
        with tempfile.TemporaryDirectory() as tmp:
            root, client = Path(tmp), FakeClient()
            app.sync(client, root, NOW, write_html=False)
            saved = root / "reports/latest.json"
            original_get = client.get

            def interrupt_detail(path, **params):
                if path.endswith("GetDetail"):
                    raise app.TemporarySyncError("学校接口响应超时。")
                return original_get(path, **params)

            with patch.object(client, "get", side_effect=interrupt_detail):
                app.sync(client, root, NOW + timedelta(minutes=1), refresh_details=True, write_html=False)
            task = app.load_json(saved, {})["tasks"][0]
            self.assertTrue(task["detail_pending"])
            self.assertIn("第 5 页", task["content"])

            client.detail["content"] = "更新为完成第 8 页。"
            app.sync(client, root, NOW + timedelta(minutes=2), write_html=False)
            task = app.load_json(saved, {})["tasks"][0]
            self.assertFalse(task["detail_pending"])
            self.assertIn("第 8 页", task["content"])
            self.assertEqual(client.detail_requests, ["task/1", "task/1"])

    def test_grade_publish_change_and_withdrawal(self):
        with tempfile.TemporaryDirectory() as tmp:
            root, client = Path(tmp), FakeClient()
            row = client.rows[0]
            row.update(scoreType=1, score=0, totalScore=10, isSynchroToMobiled=0)
            self.assertEqual(app.sync(client, root, NOW)["grades"], 0)
            row["isSynchroToMobiled"] = 1
            result = app.sync(client, root, NOW.replace(minute=1))
            self.assertEqual(result["grades"], 1)
            self.assertIn("<strong>0</strong> / 10", Path(result["report"]).read_text())
            row["score"] = 8.5
            result = app.sync(client, root, NOW.replace(minute=2))
            self.assertEqual(result["changes"], 1)
            self.assertIn("<strong>8.5</strong> / 10", Path(result["report"]).read_text())
            state = app.load_json(root / "data/state.json", {})
            self.assertEqual(state["tasks"]["task/1"]["task"]["grade"], {"score": "8.5", "total": "10"})
            row["isSynchroToMobiled"] = 0
            self.assertEqual(app.sync(client, root, NOW.replace(minute=3))["grades"], 0)

    def test_submission_filter_state_updates_without_including_non_submissions(self):
        with tempfile.TemporaryDirectory() as tmp:
            root, client = Path(tmp), FakeClient()
            row = client.rows[0]
            row.update(learningTaskState=2, isFirstSubmissionClosed=True)
            client.rows += [
                dict(row, id="submitted", learningTaskState="3", finishState=None),
                dict(row, id="graded", learningTaskState=4, finishState=1),
                dict(row, id="exempt", learningTaskState=4, finishState=6, isExempt=True),
                dict(row, id="confirm", mode=1),
                dict(row, id="unknown", learningTaskState=None, finishState=None,
                     scoreType=1, score=0, isSynchroToMobiled=1),
            ]
            report = Path(app.sync(client, root, NOW)["report"])
            html = report.read_text()
            self.assertEqual(html.count(' data-submission="submitted"'), 2)
            self.assertEqual(html.count(' data-submission="unsubmitted"'), 1)
            self.assertEqual(html.count(' data-submission=""'), 3)
            self.assertIn("未提交（已关闭）", html)

            row.update(learningTaskState=3, finishState=None, isFirstSubmissionClosed=False)
            app.sync(client, root, NOW.replace(minute=1))
            self.assertEqual(report.read_text().count(' data-submission="submitted"'), 3)
            self.assertNotIn(' data-submission="unsubmitted"', report.read_text())

    def test_record_filter_and_actual_homework_are_separate(self):
        row = {"typeName": "作业", "learningTaskState": 2}
        cases = [
            ("AD HW + Participation", "", "record"),
            ("期中考试成绩", "", "record"),
            ("复习资料", "仅供参考，无需提交。", "record"),
            ("期中考试订正", "重做错题并写下错因。", "assignment"),
            ("课堂参与练习", "请上传今天的练习。", "assignment"),
            ("第十三周", "", "uncertain"),
        ]
        for title, body, expected in cases:
            with self.subTest(title=title):
                self.assertEqual(task_metadata(row, {}, title, body)["kind"], expected)
        self.assertEqual(task_metadata(dict(row, mode=1), {}, "阅读", "")["kind"], "confirm")
        self.assertEqual(task_metadata(dict(row, isExempt=True), {}, "第十三周作业", "请提交")["kind"], "record")
        self.assertEqual(task_metadata(row, {}, "阅读 Part 1", "", [{"name": "Homework 1.pdf", "kind": "附件"}])["kind"], "assignment")
        self.assertEqual(published_grade({"scoreType": 2, "isSynchroToMobiled": 1, "levelString": "A+"}, {}),
                         {"level": "A+"})


if __name__ == "__main__":
    unittest.main()


class AccountIsolationTests(unittest.TestCase):
    def test_foreign_host_is_refused(self):
        client = app.Client(fresh=True)
        for path in ("https://example.com/collect", "//evil.example/api", "api/../../x"):
            with self.assertRaises(app.SyncError):
                client._json_request(path, {})

    def test_keychain_item_is_per_account(self):
        import importlib
        import os
        import school_keychain
        try:
            with patch.dict(os.environ, {"SP_ASSIGNMENTS_ACCOUNT": "account-2"}):
                module = importlib.reload(school_keychain)
                self.assertEqual(module.SERVICE, school_keychain.BASE_SERVICE + b".account-2")
                self.assertNotEqual(module.ITEM, module.LEGACY_ITEM)
        finally:
            os.environ.pop("SP_ASSIGNMENTS_ACCOUNT", None)
            importlib.reload(school_keychain)
        self.assertEqual(school_keychain.SERVICE, school_keychain.BASE_SERVICE)


class SubmitTests(unittest.TestCase):
    @staticmethod
    def phone():
        def document(doc_id):
            return {"id": doc_id, "type": ".pdf", "size": 120 + doc_id,
                    "name": "page.pdf", "url": f"https://schoolis.cn/doc/{doc_id}"}
        return {"id": 1, "learningTaskState": 3, "stuCommitTime": "2026-11-11T10:30:00",
                "remark": "原回答\n第二行", "learningTaskDocuments": [document(8)],
                "teacherCommentDocuments": [document(9)],
                "learningTaskStudentDocuments": [document(11), document(12)]}

    def test_sync_exposes_only_student_metadata_without_downloading_it(self):
        root = Path(self.enterContext(tempfile.TemporaryDirectory()))
        client = FakeClient()
        client.rows[0].update(id="1", learningTaskState=3)
        client.detail = self.phone()
        client.detail["learningTaskDocuments"] = []
        client.download = MagicMock()
        app.sync(client, root, NOW)
        view = desktop_bridge.snapshot(root)
        receipt = view["submission_records"]["1"]
        self.assertTrue(receipt["submitted"])
        self.assertEqual(receipt["answer"], client.detail["remark"])
        self.assertEqual(receipt["files"], [
            {"id": "11", "name": "page.pdf", "size": 131}, {"id": "12", "name": "page.pdf", "size": 132}])
        self.assertNotIn("url", str(receipt))
        self.assertNotIn("原回答", (root / "reports/latest.json").read_text())
        self.assertFalse(view["tasks"][0]["attachments"])
        client.download.assert_not_called()
        client.detail["remark"] = "新回答"
        app.sync(client, root, NOW + timedelta(minutes=1), refresh_details=True)
        self.assertNotEqual(desktop_bridge.snapshot(root)["submission_records"]["1"]["revision"], receipt["revision"])
        client.download.assert_not_called()

    def test_desktop_text_submission_forwards_answer_and_refreshes(self):
        root = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.enterContext(patch.object(app, "ROOT", root))
        self.enterContext(patch.object(app, "AttachmentWorker"))
        events = self.enterContext(patch.object(desktop_bridge, "emit"))
        client = MagicMock()
        client.get.return_value = {"learningTaskState": 2}
        client._json_request.return_value = {"state": 0, "data": True}
        self.enterContext(patch.object(app, "check_with_login", side_effect=lambda check: check(client)))
        self.enterContext(patch.object(desktop_bridge, "snapshot", return_value={
            "tasks": [{"id": "1", "status": "未提交"}]}))
        backend = desktop_bridge.DesktopBackend()
        with patch.object(backend, "synchronize") as refresh, patch.object(backend, "update_snapshot"):
            backend.handle({"action": "submit", "task": "1", "files": [], "remark": "一\n二"})
            client._json_request.assert_called_once_with("/api/LearningTask/Save", {}, body={
                "learningTaskId": "1", "remark": "一\n二", "learningTaskStudentDocuments": []})
            self.assertIsNone(events.call_args.kwargs["error"])
            # Save acknowledgement is returned first. Swift queues the regular sync separately.
            refresh.assert_not_called()
            self.assertEqual(backend.next_check, 0)
            self.assertIn("receipt", events.call_args.kwargs)
            client._json_request.reset_mock()
            backend.handle({"action": "submit", "task": "1", "files": ["data/submissions/2/b.pdf"]})
            self.assertIn("暂存", events.call_args.kwargs["error"])
            client._json_request.assert_not_called()
            client.get.return_value = {"learningTaskState": 3}
            backend.handle({"action": "submit", "task": "1", "files": [], "remark": "updated"})
            self.assertIn("覆盖", events.call_args.kwargs["error"])
            client._json_request.assert_not_called()
            client.get.return_value = self.phone()
            backend.handle({"action": "review-submission", "task": "1"})
            self.assertIsNone(events.call_args.kwargs["error"])
            record = events.call_args.kwargs["receipt"]
            self.assertEqual(len(record["files"]), 2)
            self.assertNotIn("url", str(record))
            client._json_request.assert_not_called()
            backend.handle({"action": "submit", "task": "1", "remark": "overwrite", "overwrite": True})
            self.assertIn("覆盖", events.call_args.kwargs["error"])
            self.assertEqual(events.call_args.kwargs["receipt"]["revision"], record["revision"])
            client._json_request.assert_not_called()
            upload = root / "data/submissions/1/page.pdf"
            upload.parent.mkdir(parents=True)
            upload.write_bytes(b"example")
            client.upload.return_value = {"url": "example.pdf"}
            backend.handle({"action": "submit", "task": "1", "files": ["data/submissions/1/page.pdf"],
                            "remark": "updated", "revision": record["revision"], "keep_ids": ["12"]})
            client._json_request.assert_called_once()
            saved = client._json_request.call_args.kwargs["body"]
            self.assertEqual(saved["remark"], "updated")
            docs = saved["learningTaskStudentDocuments"]
            self.assertEqual(docs[0], self.phone()["learningTaskStudentDocuments"][1])
            self.assertEqual([doc["id"] for doc in docs], [12, 0])
            self.assertEqual(docs[1]["name"], "page.pdf")
            client.upload.assert_called_once()
            client.download.assert_not_called()

    def test_remove_only_and_text_only_revisions(self):
        detail = self.phone()
        revision = school_submit.SubmissionRecord("1", detail).revision
        for ids, answer in [(["11"], detail["remark"]), ([], "只交文字"), (["11", "12"], "")]:
            client = MagicMock()
            client.get.return_value = detail
            client._json_request.return_value = {"state": 0, "data": True}
            self.assertTrue(school_submit.submit(client, "1", [], answer, revision=revision, keep_ids=ids))
            client.get.assert_called_once_with("/api/LearningTask/GetDetail", learningTaskId="1")
            client.upload.assert_not_called()
            client.download.assert_not_called()
            expected = [doc for doc in detail["learningTaskStudentDocuments"] if str(doc["id"]) in ids]
            client._json_request.assert_called_once_with("/api/LearningTask/Save", {}, body={
                "learningTaskId": "1", "remark": answer, "learningTaskStudentDocuments": expected})

    def test_no_implicit_removals_or_invalid_selection(self):
        detail = self.phone()
        client = MagicMock()
        client.get.return_value = detail
        revision = school_submit.SubmissionRecord("1", detail).revision
        for ids, text in [(None, "edit"), ([], ""), (["11", "12"], detail["remark"]),
                          (["11", "11"], "edit"), (["8"], "edit"), (["9"], "edit"),
                          (["99"], "edit"), ("11", "edit"), ([{"url": "other"}], "edit")]:
            with self.subTest(ids=ids), self.assertRaises(school_submit.SubmitError):
                school_submit.submit(client, "1", [], text, revision=revision, keep_ids=ids)
        with self.assertRaisesRegex(school_submit.SubmitError, "10"):
            school_submit.submit(client, "1", ["new.pdf"] * 9, revision=revision, keep_ids=["11", "12"])
        client.upload.assert_not_called()
        client._json_request.assert_not_called()

    def test_malformed_or_unreviewed_phone_submission_is_blocked(self):
        detail = self.phone()
        doc = detail["learningTaskStudentDocuments"][0]
        for invalid in (dict(detail, id=2), dict(detail, remark=None), dict(detail, learningTaskStudentDocuments=None),
                        dict(detail, mode=1), dict(detail, sourceType=2), dict(detail, finishState=6),
                        {k: v for k, v in detail.items() if k != "learningTaskStudentDocuments"},
                        {k: v for k, v in detail.items() if k != "remark"},
                        dict(detail, learningTaskStudentDocuments=[doc, doc]),
                        dict(detail, learningTaskStudentDocuments=[dict(doc, url="")]),
                        dict(detail, learningTaskState=2), dict(detail, learningTaskState=5),
                        dict(detail, learningTaskState=2, stuCommitTime=None)):
            client = MagicMock()
            client.get.return_value = invalid
            with self.assertRaises(school_submit.SubmitError):
                school_submit.submit(client, "1", [], "new")
            client._json_request.assert_not_called()

    def test_phone_changed_before_or_during_upload(self):
        detail = self.phone()
        revision = school_submit.SubmissionRecord("1", detail).revision
        folder = Path(self.enterContext(tempfile.TemporaryDirectory()))
        new = folder / "new.pdf"
        new.write_bytes(b"new")
        different_doc = copy.deepcopy(detail)
        different_doc["learningTaskStudentDocuments"][0]["url"] += "-new"
        for changed in (dict(detail, remark="手机有更新"), dict(detail, stuCommitTime="2026-11-11T11:05:00"),
                        different_doc, dict(detail, learningTaskStudentDocuments=[]), {"learningTaskState": 2}):
            for during in (True, False):
                client = MagicMock()
                client.get.side_effect = [detail, changed] if during else [changed]
                client.upload.return_value = {"url": "new.pdf"}
                with self.assertRaises(school_submit.SubmissionChanged) as caught:
                    school_submit.submit(client, "1", [new], "desktop", revision=revision, keep_ids=["12"])
                self.assertNotEqual(caught.exception.receipt["revision"], revision)
                self.assertEqual(client.upload.call_count, int(during))
                client._json_request.assert_not_called()

    def test_lost_save_response_never_replays_upload_or_save(self):
        for failure in [app.LoginRequired("expired"), app.TemporarySyncError("offline"), OSError("lost")]:
            client = MagicMock()
            client.get.return_value = {"learningTaskState": 2}
            client._json_request.side_effect = failure
            with self.assertRaises(school_submit.SaveUnconfirmed):
                app.check_with_login(lambda active: school_submit.submit(active, "1", [], "text"), client=client)
            client._json_request.assert_called_once()

    def test_server_rejection_is_not_a_success(self):
        client = MagicMock()
        client.get.return_value = {"learningTaskState": 2}
        client._json_request.return_value = {"state": 0, "data": False}
        with self.assertRaisesRegex(school_submit.SubmitError, "未接受"):
            school_submit.submit(client, "1", [], "answer")

    def test_failed_readback_does_not_replay_successful_save(self):
        root = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.enterContext(patch.object(app, "ROOT", root))
        self.enterContext(patch.object(app, "AttachmentWorker"))
        events = self.enterContext(patch.object(desktop_bridge, "emit"))
        client = MagicMock()
        client.get.side_effect = [{"learningTaskState": 2}, app.SyncError("offline")]
        client._json_request.return_value = {"state": 0, "data": True}
        self.enterContext(patch.object(app, "check_with_login", side_effect=lambda check: check(client)))
        self.enterContext(patch.object(desktop_bridge, "snapshot", return_value={
            "tasks": [{"id": "1", "status": "未提交"}]}))
        desktop_bridge.DesktopBackend().handle({"action": "submit", "task": "1", "remark": "text"})
        client._json_request.assert_called_once()
        self.assertIsNone(events.call_args.kwargs["receipt"])
        self.assertIsNone(events.call_args.kwargs["error"])

    def test_incomplete_upload_or_concurrent_submission_never_overwrites(self):
        client = MagicMock()
        with tempfile.TemporaryDirectory() as folder:
            file = Path(folder) / "q.pdf"
            file.write_bytes(b"test")
            client.get.return_value = {"learningTaskState": 2}
            client.upload.return_value = {}
            with self.assertRaisesRegex(school_submit.SubmitError, "附件地址"):
                school_submit.submit(client, "1", [file], "test")
            client.upload.return_value = {"url": "example.pdf"}
            client.get.side_effect = [{"learningTaskState": 2}, {"learningTaskState": 3}]
            with self.assertRaisesRegex(school_submit.SubmitError, "覆盖"):
                school_submit.submit(client, "1", [file], "test")
            client._json_request.assert_not_called()


    def test_graded_work_cannot_be_uploaded_or_resubmitted(self):
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / "answer.pdf"
            path.write_bytes(b"answer")
            for detail in ({"learningTaskState": "4"},
                           {"isSynchroToMobiled": True, "scoreType": 1, "score": 0},
                           {"isSynchroToMobiled": True, "scoreType": 2, "levelString": "A"}):
                client = MagicMock()
                client.get.return_value = detail
                with self.assertRaisesRegex(school_submit.SubmitError, "已评分"):
                    school_submit.submit(client, "1", [path])
                client.upload.assert_not_called()
                client._json_request.assert_not_called()
            client = MagicMock()
            client.get.side_effect = [{"learningTaskState": 2}, {"learningTaskState": 4}]
            client.upload.return_value = {"url": "test.pdf"}
            with self.assertRaisesRegex(school_submit.SubmitError, "已评分"):
                school_submit.submit(client, "1", [path])
            client.upload.assert_called_once()
            client._json_request.assert_not_called()

    def test_submit_requires_nonempty_answer_or_files_and_task(self):
        with self.assertRaises(school_submit.SubmitError):
            school_submit.check("", ["a.txt"])
        with self.assertRaises(school_submit.SubmitError):
            school_submit.check("1", [])
        with self.assertRaises(school_submit.SubmitError):
            school_submit.check("1", ["/tmp/definitely-missing-file.txt"])

    def test_schoolis_text_only_uses_native_answer_and_no_upload(self):
        client = MagicMock()
        client.get.return_value = {"learningTaskState": 2}
        client._json_request.return_value = {"state": 0, "data": True}
        answer = "   第一题\n\n2. 🌍\n"
        self.assertTrue(school_submit.submit(client, "q", [], answer))
        client.upload.assert_not_called()
        client.get.assert_called_once_with("/api/LearningTask/GetDetail", learningTaskId="q")
        client._json_request.assert_called_once_with("/api/LearningTask/Save", {}, body={
            "learningTaskId": "q", "remark": answer, "learningTaskStudentDocuments": []})

    def test_text_submission_guards_match_schoolis(self):
        client = MagicMock()
        for answer in ("", "\n \t", "文" * 1001, "文" * 999 + "🌍", 12):
            with self.assertRaises(school_submit.SubmitError):
                school_submit.submit(client, "q", [], answer)
        client.get.assert_not_called()
        client.get.return_value = {"learningTaskState": 4}
        with self.assertRaisesRegex(school_submit.SubmitError, "已评分"):
            school_submit.submit(client, "q", [], "文" * 998 + "🌍")
        client._json_request.assert_not_called()
        with tempfile.TemporaryDirectory() as folder:
            file = Path(folder) / "example.pdf"
            file.write_bytes(b"attachment")
            with self.assertRaisesRegex(school_submit.SubmitError, "1000"):
                school_submit.submit(client, "q", [file], "a" * 1001)
            client.upload.assert_not_called()

    def test_submit_uploads_then_saves(self):
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / "answer.pdf"
            path.write_bytes(b"%PDF-1.4 test")
            client = MagicMock()
            client.get.return_value = {"learningTaskState": 3, "isSynchroToMobiled": False,
                                       "remark": "previous", "learningTaskStudentDocuments": []}
            revision = school_submit.SubmissionRecord("1000001", client.get.return_value).revision
            client._json_request.return_value = {"state": 0, "data": True}
            with patch.object(school_submit.school, "unwrap", side_effect=lambda value: value.get("data")):
                client.upload.return_value = {"url": "test.pdf"}
                school_submit.submit(client, "1000001", [path], "done", revision=revision, keep_ids=[])
            client.upload.assert_called_once()
            body = client._json_request.call_args[1]["body"]
            self.assertEqual(body["learningTaskId"], "1000001")
            self.assertEqual(body["remark"], "done")
            self.assertEqual(body["learningTaskStudentDocuments"][0]["type"], ".pdf")
            self.assertEqual(body["learningTaskStudentDocuments"][0]["id"], 0)


class SubmitFormatTests(unittest.TestCase):
    def test_unsupported_extension_is_refused(self):
        with tempfile.TemporaryDirectory() as folder:
            bad = Path(folder) / "notes.exe"
            bad.write_bytes(b"x")
            with self.assertRaises(school_submit.SubmitError):
                school_submit.prepare([bad], folder)

    def test_heic_is_converted_to_jpeg(self):
        with tempfile.TemporaryDirectory() as folder:
            # Use a real PNG. A file containing only the word "jpeg" always skipped this test.
            source = Path(__file__).resolve().parents[1] / "Desktop/BookOtter.png"
            heic = Path(folder) / "IMG_0001.heic"
            subprocess.run(["/usr/bin/sips", "-s", "format", "heic", str(source), "--out", str(heic)],
                                  capture_output=True, check=False)
            if not heic.is_file():
                self.skipTest("sips cannot write HEIC here")
            other = heic.with_suffix(".heif")
            other.write_bytes(heic.read_bytes())
            prepared = school_submit.prepare([heic, other], folder)
            self.assertNotEqual(prepared[0], prepared[1])
            self.assertTrue(all(path.read_bytes().startswith(b"\xff\xd8") for path in prepared))
            self.assertEqual(prepared[0].suffix.lower(), ".jpg")
            self.assertTrue(prepared[0].is_file())
