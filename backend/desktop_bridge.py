"""Local JSON pipe between the Mac app and the existing school sync engine."""
from concurrent.futures import ThreadPoolExecutor
from datetime import datetime, timedelta
import json
import os
import sys
import time

import school_tasks as school
from school_submit import SaveUnconfirmed, SubmissionChanged, SubmissionRecord, submit as submit_task
from school_grades import DYNAMIC_FILE, DYNAMIC_STATUS_FILE, add_count_estimates, category_history, retain_category_history, course_categories, read_dump, semester_summary
from school_timetable import REFRESH_SECONDS, TIMETABLE_FILE, load_timetable, read_timetable, week_start
from task_report import SUBJECT_NAMES, display_status, pending, submission_bucket, task_summary
from task_records import flag, number, pending_maximum, project_name, published_grade

GRADE_FILE = "data/semester-grades.json"
GRADE_STATUS_FILE = "data/semester-grades-status.json"
GRADE_REFRESH_SECONDS = 15 * 60
FOCUS_REFRESH_SECONDS = 60


def stale(checked, now, interval):
    # Wall time includes Mac sleep. Monotonic deadlines below are for retries only.
    return checked is None or not 0 <= (now - checked).total_seconds() < interval


def grade_label(grade):
    if not grade:
        return None
    if grade.get("level"):
        return grade["level"]
    if grade.get("score") is None:
        return None
    return f"{grade['score']} / {grade['total']}" if grade.get("total") else f"{grade['score']} 分"


def snapshot_date(value):
    date = school.due_date(value)
    return date.isoformat(timespec="seconds") if date else None


def grade_semester(client, now):
    semester = school.get_semester(client)
    start = school.due_date(semester.get("startDate"))
    end = school.due_date(semester.get("endDate"))
    if start is None or end is None or not start.date() <= now.date() <= end.date():
        raise school.SyncError("学校未提供可核对的当前学期日期，已保留上次成绩。")
    return semester, start, end


def semester_grades(client, now, root=None, progress=None, *, detail_budget=30):
    semester, start, end = grade_semester(client, now)
    rows = school.collect_term_rows(client, semester, start.date().isoformat(), end.date().isoformat())
    grades = normalize_term_grades(rows, semester, start, end, now)
    if root is not None and grades["ungraded"]:
        if progress:
            progress("projects")
        attach_projects(client, root, grades, detail_budget)
    return grades


def attach_projects(client, root, grades, budget=30):
    # Task type and grade category can differ. Prefer the teacher's assignment.
    try:
        old = school.load_json(root / GRADE_FILE, {})
    except (OSError, ValueError):
        old = {}
    previous = old.get("ungraded") if isinstance(old, dict) and old.get("semester_id") == grades["semester_id"] else None
    known = {item.get("id"): item.get("project") for item in previous if isinstance(item, dict)
             and isinstance(item.get("project"), str)} if isinstance(previous, list) else {}
    for item in grades["ungraded"]:
        ident = item["id"]
        try:
            raw = school.load_json(root / "data/tasks" / school.fingerprint(ident)[:24] / "source.json", {})
            detail = raw.get("detail") if isinstance(raw, dict) else None
            name = project_name(detail) if isinstance(detail, dict) and detail else known.get(ident)
            if not name and not detail and budget:
                budget -= 1
                detail = client.get("/api/LearningTask/GetDetail", learningTaskId=ident)
                name = project_name(detail) if isinstance(detail, dict) else None
            if name:
                item["project"] = name
        except (school.LoginRequired, school.RateLimited):
            raise
        except (OSError, ValueError, school.SyncError):
            budget = 0


def normalize_term_grades(rows, semester, start, end, now):
    records, ungraded = [], []
    for row in rows:
        course = row.get("subjectName") or row.get("subjectEName") or "未标明科目"
        day = school.due_date(row.get("beginTime"))
        if day and not start.date() <= day.date() <= end.date():
            continue
        item = {"id": str(row["id"]), "course": course, "title": row.get("name") or "未命名任务",
                "category": row.get("typeName") or row.get("typeEName") or ""}
        if not flag(row.get("isSynchroToMobiled")):
            maximum = pending_maximum(row, {})
            if maximum:
                ungraded.append(dict(item, maximum=maximum))
            continue
        grade = published_grade(row, {}) or {}
        records.append({**item, "day": day.date().isoformat() if day else None,
                        "exempt": flag(row.get("isExempt")) or row.get("finishState") in (6, "6"), **grade})
    return {"semester_id": str(semester["id"]), "start_day": start.date().isoformat(),
            "end_day": end.date().isoformat(), "checked_at": now.isoformat(), "records": records,
            "source_published_count": len(records), "ungraded": ungraded}


def import_grade_dump(root, folder):
    semester, captured, dynamic, rows = read_dump(folder)
    start, end = (school.due_date(semester.get(key)) for key in ("startDate", "endDate"))
    if start is None or end is None or not start.date() <= captured.date() <= end.date() or not isinstance(rows, list):
        raise school.SyncError("校宝采集文件的学期、时间或计分列表无法核对。")
    grades = normalize_term_grades(rows, semester, start, end, captured)
    # Construct both snapshots before touching either cache.
    updated = 0
    for path, data in ((GRADE_FILE, grades), (DYNAMIC_FILE, dynamic)):
        try:
            old = school.load_json(root / path, {})
        except ValueError:
            old = {}
        previous = school.due_date(old.get("checked_at")) if isinstance(old, dict) else None
        if path == DYNAMIC_FILE:
            retain_category_history(root, old, data)
        if previous is None or previous <= captured:
            school.save_json(root / path, data)
            updated += 1
    return {"courses": len(dynamic["courses"]), "published_entries": len(grades["records"]), "updated": updated}


def grade_snapshot(root, state, subjects):
    try:
        imported = school.load_json(root / GRADE_FILE, {})
    except (OSError, ValueError):
        imported = {}
    if not isinstance(imported, dict):
        imported = {}
    local_semester = state.get("semester_id")
    external_at = school.due_date(imported.get("checked_at"))
    local_at = school.due_date(state.get("last_success"))
    other_semester = local_semester is not None and imported.get("semester_id") != str(local_semester)
    if other_semester and (external_at is None or (local_at and local_at > external_at)):
        imported = {}
    history = imported.get("records", [])
    if not isinstance(history, list) or any(
        not isinstance(record, dict) or
        not all(isinstance(record.get(key), str) for key in ("id", "course", "title", "category")) or
        not isinstance(record.get("exempt"), bool) or
        any(record.get(key) is not None and not isinstance(record[key], str) for key in ("day", "score", "total", "level"))
        for record in history
    ):
        imported = {}
        history = []
    merge_local = not (imported and other_semester)
    lower = imported.get("start_day") or state.get("semester_start")
    upper = imported.get("end_day") or state.get("semester_end")
    imported_at = school.due_date(imported.get("checked_at"))
    cached = {record["id"]: record for record in history}
    pending_rows = imported.get("ungraded")
    remaining = {r["id"]: r for r in pending_rows if isinstance(r, dict)
                 and all(isinstance(r.get(k), str) for k in ("id", "course", "category", "title"))
                 and type(r.get("maximum")) in (int, float) and 0 < r["maximum"] <= 1_000_000
                 } if isinstance(pending_rows, list) else {}
    for ident, entry in (state.get("tasks", {}) if merge_local else {}).items():
        task = entry.get("task") or {}
        day = school.due_date(task.get("published")) or school.due_date(task.get("started"))
        day = day.date().isoformat() if day else None
        if day and ((lower and day < lower) or (upper and day > upper)):
            continue
        grade = task.get("grade")
        last_seen = school.due_date(entry.get("last_seen") or entry.get("first_seen"))
        if imported_at and (not last_seen or last_seen < imported_at) and (
                ident in cached or isinstance(pending_rows, list)):
            continue
        if not local_at or last_seen == local_at:
            previous = remaining.pop(ident, {})
            maximum = task.get("pending_maximum")
            if not grade and maximum and task.get("status") != "免交" and str(task.get("submission_state")) != "4":
                remaining[ident] = {"id": ident, "course": task["subject"], "title": task["title"],
                                    "category": task.get("task_type") or "", "maximum": maximum,
                                    "project": task.get("project") or previous.get("project")}
        if not grade:
            cached.pop(ident, None)
            continue
        cached[ident] = {"id": ident, "course": task["subject"], "title": task["title"], "day": day,
                         "category": task.get("task_type") or "", "exempt": task.get("status") == "免交", **grade}
    records = [dict(record, subject=subjects.get(record["course"], record["course"])) for record in cached.values()]
    try:
        status = school.load_json(root / GRADE_STATUS_FILE, {})
    except (OSError, ValueError):
        status = {}
    if not isinstance(status, dict):
        status = {}
    semester_id = imported.get("semester_id") or (str(local_semester) if local_semester is not None else None)
    try:
        dynamic = school.load_json(root / DYNAMIC_FILE, {})
        dynamic_status = school.load_json(root / DYNAMIC_STATUS_FILE, {})
    except (OSError, ValueError):
        dynamic, dynamic_status = {}, {}
    if not isinstance(dynamic, dict) or not isinstance(dynamic.get("courses"), list) or not snapshot_date(dynamic.get("checked_at")):
        dynamic = {}
    if semester_id is not None and dynamic.get("semester_id") != semester_id:
        dynamic = {}
    if dynamic and imported.get("semester_id") == dynamic.get("semester_id"):
        add_count_estimates(dynamic, history)
    observations = category_history(root, semester_id or dynamic.get("semester_id"), (dynamic,))
    if dynamic:
        dynamic["checked_at"] = snapshot_date(dynamic.get("checked_at"))
    school_gpa = number(dynamic.get("gpa")) if dynamic.get("gpa") is not None else imported.get("school_gpa")
    return {"semester_id": semester_id or dynamic.get("semester_id"),
            "school_gpa": school_gpa, "school_scores": imported.get("school_scores", []),
            "start_day": lower, "end_day": upper, "checked_at": snapshot_date(imported.get("checked_at")),
            "last_attempt_at": snapshot_date(status.get("attempted_at")), "sync_issue": status.get("error"),
            "dynamic": dynamic or None, "category_history": observations,
            "dynamic_issue": dynamic_status.get("error") if isinstance(dynamic_status, dict) else None,
            "source_published_count": imported.get("source_published_count"),
            "ungraded": [r for key, r in remaining.items() if key not in cached],
            "full_task_snapshot": isinstance(pending_rows, list),
            "records": sorted(records, key=lambda x: (x.get("day") or "", x["id"]), reverse=True)}


def cached_receipt(root, ident):
    # Read the same private detail cache as the sync worker. These files are not task
    # attachments and must never enter its download queue, reports or widget payload.
    path = root / "data/tasks" / school.fingerprint(ident)[:24] / "source.json"
    try:
        archived = school.load_json(path, {})
        if isinstance(archived, dict) and archived.get("detail"):
            checked = school.due_date(archived.get("detail_checked_at"))
            record = SubmissionRecord(ident, archived["detail"], checked.timestamp() if checked else 0)
            if record.submitted:
                return record.receipt()
    except (school.SyncError, OSError, ValueError, TypeError):
        # A missing or damaged cache must not take down the entire task list.
        pass
    return None


def snapshot(root, model_dir=None):
    latest = school.load_latest_report(root)
    checked_at = school.due_date(latest.get("checked_at"))
    recent_start = school.task_window_start(checked_at) if checked_at else None
    daily = school.load_json(root / "data/report-days" / f"{checked_at:%Y-%m-%d}.json", {}) if checked_at else {}
    current = {task["id"]: task for task in latest.get("tasks", [])}
    notes = school.load_json(root / "data/任务中文备注.json", {})
    archive = school.load_json(root / "data/state.json", {})
    state = archive.get("tasks", {})
    model_dir = model_dir or school.translation_model(root)
    subjects = ({value: key for key, value in SUBJECT_NAMES.items()} if model_dir.name == "zh-en" else SUBJECT_NAMES)
    index = school.load_json(root / "data/semester-task-index.json", {})
    historical = {item["id"]: item for item in index.get("tasks", [])} if (
        index.get("semester_id") == str(archive.get("semester_id"))) else {}
    book = grade_snapshot(root, archive, subjects)
    grades = {}
    if book.get("semester_id") in (None, str(archive.get("semester_id"))):
        grades = {record["id"]: grade_label(record) for record in book["records"] if not record["exempt"]}
    english_names = {item["name"]: item["english_name"] for item in (book.get("dynamic") or {}).get("courses", [])}
    cards = []
    receipts = {}
    for ident, task in (historical | daily | current).items():
        course = task["subject"]
        indexed_only = ident in historical and ident not in daily and ident not in current
        english = task.get("course_english") or english_names.get(course)
        if indexed_only:
            title, brief, actions, submission, translated = task["title"], task["title"], [], None, False
        else:
            title, brief, actions, submission, translated = task_summary(task, notes.get(ident, {}), model_dir)
        assigned = school.due_date(task.get("published")) or school.due_date(task.get("started"))
        if not assigned:
            assigned = school.due_date(state.get(ident, {}).get("first_seen"))
        due = school.due_date(task.get("due"))
        # A long project may have started before the detail window but still have
        # a current deadline. Only trust explicit open states in a list-only row.
        bucket = submission_bucket(task)
        if bucket == "submitted" or str(task.get("submission_state")) in ("3", "5"):
            receipt = cached_receipt(root, ident)
            if receipt:
                receipts[ident] = receipt
        explicit_open = bucket == "unsubmitted" or (
            task.get("kind") == "confirm" and str(task.get("submission_state")) == "2")
        actionable = pending(task)
        active = ident in current or (indexed_only and explicit_open and actionable and
                                     recent_start is not None and due is not None and due >= recent_start)
        grade = grades.get(ident) or grade_label(task.get("grade"))
        graded = grade is not None or (
            str(task.get("submission_state")) == "4" and task.get("status") != "免交")
        cards.append({
            "id": ident, "course": course, "course_english": english, "indexed_only": indexed_only,
            "subject": english if model_dir.name == "zh-en" and english and not course.isascii() else subjects.get(course, course),
            "title": title, "brief": brief, "actions": actions, "submission": submission or None,
            "translated": translated, "original_title": task["title"], "original": task.get("content") or "",
            "detail_pending": bool(task.get("detail_pending")),
            "kind": task.get("kind", "uncertain"),
            "status": "已批改" if graded else display_status(task, active),
            "submission_bucket": bucket,
            "pending": not graded and active and actionable,
            "grade": grade,
            "assigned_day": assigned.date().isoformat() if assigned else None,
            "due": due.isoformat(timespec="seconds") if due else None,
            "attachments": task["attachments"],
            "task_type": task.get("task_type") or "",
        })
    status = school.load_json(root / "data/status.json", {})
    settings = school.load_json(root / ".private/auto-login.json", {})
    timetable = load_timetable(root)
    if timetable is not None:
        timetable["courses"] = [dict(course, title=subjects.get(course["title"], course["title"]))
                                for course in timetable["courses"]]
    return {
        "checked_at": checked_at.isoformat(timespec="seconds") if checked_at else None,
        "tasks": cards,
        "submission_records": receipts,
        "warning_count": len(latest.get("warnings", [])),
        "auto_login": settings.get("enabled") is True,
        "has_session": (root / ".private/session.json").is_file(),
        "sync_error": desktop_error(status.get("error")),
        "retry_at": status.get("retry_at"),
        "requires_login": bool(status.get("requires_login")),
        "timetable": timetable,
        "grade_book": book,
    }


def desktop_error(message):
    if message and ".command" in message:
        if "验证" in message:
            return "学校要求验证。请在设置中打开学校登录窗口。"
        return "学校会话已过期。请在设置中更新登录。"
    return message


def emit(event, **data):
    print(json.dumps({"event": event, **data}, ensure_ascii=False), flush=True)


class DesktopBackend:
    def __init__(self):
        self.root = school.ROOT
        self.session = school.SyncSession()
        self.worker = school.AttachmentWorker()
        self.model_dir = school.translation_model(self.root)
        self.cached_stamp = None
        self.next_check = 0.0
        self.rate_limit_until = 0.0
        self.failures = 0
        self.login_block = None
        self.next_timetable = 0.0
        self.timetable_login_block = None
        self.timetable_failures = 0
        self.next_grades = 0.0
        self.grade_login_block = None
        self.grade_failures = 0
        self.last_grades = None
        self.last_timetable = None
        self.timetable_week = None
        self.score_signature = None
        self.grades_changed = False
        now = datetime.now(school.TZ)
        try:
            status = school.load_json(self.root / "data/status.json", {})
        except (OSError, ValueError):
            status = {}
        if isinstance(status, dict) and (retry_at := school.due_date(status.get("retry_at"))):
            self.failures = 1
            self.next_check = time.monotonic() + max(0, (retry_at - now).total_seconds())
            if status.get("server_wait"):
                self.rate_limit_until = self.next_check

    def update_snapshot(self):
        paths = ("reports/latest.json", "data/status.json", "data/state.json",
                 "data/任务中文备注.json", "data/semester-task-index.json", "data/category-history", ".private/session.json", ".private/auto-login.json", TIMETABLE_FILE,
                 GRADE_FILE, GRADE_STATUS_FILE, DYNAMIC_FILE, DYNAMIC_STATUS_FILE)
        stamp = [self.model_dir]
        for name in paths:
            try:
                stat = (self.root / name).stat()
                stamp.append((stat.st_ino, stat.st_mtime_ns))
            except FileNotFoundError:
                stamp.append(None)
        if stamp != self.cached_stamp:
            data = snapshot(self.root, self.model_dir)
            timetable = data.get("timetable") or {}
            self.last_timetable = school.due_date(timetable.get("checked_at"))
            self.timetable_week = timetable.get("start_day")
            book = data["grade_book"]
            summary = school.due_date((book.get("dynamic") or {}).get("checked_at"))
            records = school.due_date(book.get("checked_at"))
            self.last_grades = min(summary, records) if summary and records else None
            scores = {row["id"]: (row.get("score"), row.get("total"), row.get("level"), row.get("exempt"))
                      for row in book["records"]}
            if self.score_signature is not None and self.score_signature != scores:
                self.grades_changed = True
            self.score_signature = scores
            emit("snapshot", data=data)
            self.cached_stamp = stamp

    def should_poll(self, now):
        if not school.check_slot(now) or time.monotonic() < max(self.next_check, self.rate_limit_until):
            return False
        return self.login_block is None or self.login_block != (school.session_stamp(),)

    def timetable_due(self, now, focused):
        if time.monotonic() < max(self.next_timetable, self.rate_limit_until):
            return False
        interval = FOCUS_REFRESH_SECONDS if focused else (5 * 60 if school.check_slot(now) else REFRESH_SECONDS)
        return (self.timetable_login_block != (school.session_stamp(),) and
                (self.timetable_week != week_start(now.date()).isoformat() or
                 stale(self.last_timetable, now, interval)))

    def grades_due(self, now, focused):
        if time.monotonic() < max(self.next_grades, self.rate_limit_until):
            return False
        interval = GRADE_REFRESH_SECONDS if school.check_slot(now) else 60 * 60
        if focused or self.grades_changed:
            interval = FOCUS_REFRESH_SECONDS
        return self.grade_login_block != (school.session_stamp(),) and stale(self.last_grades, now, interval)

    def wait_for_server(self, exc):
        cached_until = self.session.client.rate_limit_until if self.session.client else 0.0
        self.rate_limit_until = max(self.rate_limit_until, cached_until, time.monotonic() + exc.retry_after)

    def synchronize_dynamic_grades(self, now):
        def read(client):
            semester, _, _ = grade_semester(client, now)
            ident = semester["id"]
            data = semester_summary(client, ident, now)
            previous = school.load_json(self.root / DYNAMIC_FILE, {})
            def read_categories(course):
                try:
                    course["categories"] = course_categories(client, ident, course)
                except (school.RateLimited, school.LoginRequired, school.TemporarySyncError):
                    # An interrupted read must not replace an intact set of categories.
                    raise
                except (school.SyncError, ValueError, TypeError, KeyError):
                    return

            # Keep read-only requests bounded. Don't enqueue another batch after
            # a timeout, login challenge or Retry-After from the school.
            courses = data["courses"]
            with ThreadPoolExecutor(max_workers=3) as pool:
                for start in range(0, len(courses), 3):
                    futures = [pool.submit(read_categories, course) for course in courses[start:start + 3]]
                    failures = [error for f in futures if (error := f.exception()) is not None]
                    if failures:
                        limited = [e for e in failures if isinstance(e, school.RateLimited)]
                        if limited:
                            raise max(limited, key=lambda e: e.retry_after)
                        raise failures[0]
            retain_category_history(self.root, previous, data)
            school.save_json(self.root / DYNAMIC_FILE, data)
            if any("categories" not in course for course in data["courses"]):
                return "校宝部分课程的评估项目暂不可用。"
            return None

        issue = None
        try:
            issue = school.check_with_login(read)
        except (school.RateLimited, school.LoginRequired) as exc:
            issue = desktop_error(str(exc))
            raise
        except school.SyncError as exc:
            issue = desktop_error(str(exc))
        except (OSError, ValueError, TypeError, KeyError):
            issue = "校宝动态成绩暂时无法读取，已保留上次结果。"
        finally:
            school.save_json(self.root / DYNAMIC_STATUS_FILE, {"attempted_at": now.isoformat(), "error": issue})
        return issue

    def synchronize_grades(self, now, *, manual):
        started = time.monotonic()
        if started < self.rate_limit_until:
            raise school.RateLimited(self.rate_limit_until - started)
        emit("working", operation="grades")
        try:
            with school.lock(self.root, "grades"):
                issue = self.synchronize_dynamic_grades(now)
                # Publish the GPA without waiting for all the pages of task scores.
                self.update_snapshot()

                def progress(stage):
                    emit("grade-progress", operation="grades", stage=stage)
                progress("records")
                grades = school.check_with_login(lambda client: semester_grades(
                    client, now, self.root, progress, detail_budget=30 if manual else 3))
                school.save_json(self.root / GRADE_FILE, grades)
        except school.RateLimited as exc:
            self.wait_for_server(exc)
            raise
        except school.LoginRequired:
            self.grade_login_block = (school.session_stamp(),)
            raise
        except (school.SyncError, OSError, ValueError, KeyError, TypeError):
            self.defer_grades()
            raise
        else:
            self.grade_login_block = None
            if issue:
                self.defer_grades()
            else:
                self.grade_failures = 0
                self.next_grades = 0.0

    def defer_grades(self):
        self.grade_failures += 1
        self.next_grades = time.monotonic() + min(900, 60 * 2 ** min(self.grade_failures - 1, 4))
        self.grades_changed = True

    def synchronize_timetable(self, now):
        started = time.monotonic()
        if started < self.rate_limit_until:
            raise school.RateLimited(self.rate_limit_until - started)
        emit("working", operation="timetable")
        try:
            client = self.session.client
            if client is not None and client.auth_stamp != school.session_stamp():
                client = None
            data = school.check_with_login(lambda active: read_timetable(active, now), client)
            school.save_json(self.root / TIMETABLE_FILE, data)
        except school.LoginRequired:
            self.timetable_login_block = (school.session_stamp(),)
            raise
        except school.RateLimited as exc:
            self.wait_for_server(exc)
            self.next_timetable = self.rate_limit_until
            raise
        except school.TemporarySyncError:
            self.timetable_failures += 1
            self.next_timetable = time.monotonic() + school.recovery_delay(self.timetable_failures)
            raise
        except (school.SyncError, OSError, ValueError):
            self.next_timetable = time.monotonic() + 5 * 60
            raise
        else:
            self.timetable_login_block = None
            self.timetable_failures = 0
            self.next_timetable = 0.0

    def synchronize(self, now, *, manual):
        started = time.monotonic()
        if started < self.rate_limit_until:
            raise school.RateLimited(self.rate_limit_until - started)
        self.next_check = started + school.POLL_SECONDS
        emit("working", operation="sync")
        try:
            self.session.run(now, downloads_worker=self.worker, refresh_details=manual, write_html=False)
        except school.SyncBusy:
            self.next_check = started + 5
            if manual:
                raise
        except school.LoginRequired as exc:
            self.login_block = (school.session_stamp(),)
            school.record_failure(exc)
            raise
        except (school.SyncError, OSError, ValueError) as exc:
            self.failures += 1
            if isinstance(exc, school.RateLimited):
                self.wait_for_server(exc)
                self.next_check = self.rate_limit_until
            elif isinstance(exc, school.TemporarySyncError):
                self.next_check = time.monotonic() + school.recovery_delay(self.failures)
            else:
                self.next_check = time.monotonic() + min(900, school.POLL_SECONDS * 2 ** min(self.failures - 1, 4))
            retry_at = None
            if isinstance(exc, (school.TemporarySyncError, school.RateLimited)):
                remaining = max(0, self.next_check - time.monotonic())
                retry_at = datetime.now(school.TZ) + timedelta(seconds=remaining + 1)
            school.record_failure(exc, retry_at=retry_at)
            raise
        else:
            self.failures = 0
            self.login_block = None
            # Leave room for manual actions even when the previous poll took a minute.
            self.next_check = max(self.next_check, time.monotonic() + 12)

    def handle(self, request):
        action = request.get("action")
        operation = action
        now = datetime.now(school.TZ)
        error = None
        requires_login = False
        receipt = None
        unconfirmed = False
        try:
            if action == "poll":
                language = request.get("language")
                if language in ("en", "zh-Hans"):
                    self.model_dir = self.model_dir.with_name("zh-en" if language == "en" else "en-zh")
                self.update_snapshot()
                if request.get("automatic"):
                    focus = request.get("focus")
                    timetable_due = self.timetable_due(now, focus == "timetable")
                    grades_due = self.grades_due(now, focus == "grades")
                    if focus == "grades" and grades_due:
                        operation = "grades"
                    elif timetable_due:
                        operation = "timetable"
                    elif grades_due and (self.last_grades or self.grades_changed):
                        operation = "grades"
                    elif self.should_poll(now):
                        operation = "sync"
                        try:
                            with school.lock(self.root, "watch"):
                                self.synchronize(now, manual=False)
                        except school.SyncBusy:
                            self.next_check = time.monotonic() + 5
                    elif grades_due:
                        operation = "grades"
                    if operation == "timetable":
                        self.synchronize_timetable(now)
                    elif operation == "grades":
                        self.synchronize_grades(now, manual=False)
            elif action == "sync":
                self.synchronize(now, manual=True)
            elif action == "timetable":
                self.synchronize_timetable(now)
            elif action == "grades":
                self.synchronize_grades(now, manual=True)
            elif action == "import-grade-dump":
                emit("working", operation=action)
                with school.lock(self.root, "grades"):
                    try:
                        result = import_grade_dump(self.root, request["path"])
                    except (OSError, ValueError, KeyError, TypeError, AttributeError) as exc:
                        raise school.SyncError("无法导入校宝采集文件，请选择包含原始成绩响应的目录。") from exc
                    if not result["updated"]:
                        raise school.SyncError("本机已有更新的校宝成绩，已使用较新的记录。")
            elif action in ("submit", "review-submission"):
                emit("working", operation=action)
                staged = []
                root_path = os.path.realpath(self.root)
                task_id = request.get("task")
                if not isinstance(task_id, str) or not task_id.strip() or task_id in (".", "..") or "/" in task_id:
                    raise school.SyncError("缺少有效的任务编号，无法提交。")
                if action == "review-submission":
                    receipt = school.check_with_login(lambda client: SubmissionRecord.fetch(client, task_id)).receipt()
                    return
                staging = os.path.join(root_path, "data", "submissions", task_id)
                for name in request.get("files") or []:
                    path = os.path.realpath(name if os.path.isabs(name) else os.path.join(root_path, name))
                    if os.path.dirname(path) != staging:
                        raise school.SyncError("只能提交暂存目录里的文件。")
                    staged.append(path)
                with school.lock(self.root, "submit"):
                    tasks = snapshot(self.root, self.model_dir)["tasks"]
                    target = next((task for task in tasks if task["id"] == request.get("task")), None)
                    if target is None:
                        raise school.SyncError("未找到这项作业，请先同步。")
                    if target["status"] == "已批改":
                        raise school.SyncError("这项作业已评分，无法再次提交。")
                    if request.get("revision") is not None and not isinstance(request.get("remark"), str):
                        raise school.SyncError("请先核对校宝原来的文字回答。")
                    school.check_with_login(lambda client: submit_task(
                        client, task_id, staged, request.get("remark", ""),
                        revision=request.get("revision"), keep_ids=request.get("keep_ids")))
                # Never retry a successful Save because a follow-up read failed.
                try:
                    receipt = school.check_with_login(lambda client: SubmissionRecord.fetch(client, task_id)).receipt()
                except (school.SyncError, OSError, ValueError, TypeError):
                    pass
                self.next_check = 0
            elif action == "configure":
                emit("working", operation="configure")
                school.configure_auto_login(request["name"], request.pop("password"))
                self.next_timetable = 0.0
                self.next_grades = 0.0
            elif action == "verify":
                emit("working", operation="verify")
                school.accept_browser_session(request.pop("cookies", []))
                self.next_timetable = 0.0
                self.next_grades = 0.0
        except SaveUnconfirmed as exc:
            unconfirmed = True
            error = str(exc)
        except SubmissionChanged as exc:
            receipt = exc.receipt
            error = str(exc)
        except school.SyncError as exc:
            error = desktop_error(str(exc))
            requires_login = isinstance(exc, school.LoginRequired)
        except ImportError:
            error = "本地运行组件缺失，请重新运行安装。"
        except (OSError, ValueError, KeyError, TypeError):
            error = "本地数据或同步环境暂时无法读取。"
        finally:
            if operation == "grades":
                try:
                    school.save_json(self.root / GRADE_STATUS_FILE, {"attempted_at": now.isoformat(), "error": error})
                except OSError:
                    error = error or "无法写入成绩同步状态。"
            try:
                if operation not in ("submit", "review-submission"):
                    self.update_snapshot()
                if operation in ("grades", "import-grade-dump") and not error and not self.grade_failures:
                    self.grades_changed = False
            except (OSError, ValueError, KeyError):
                error = error or "暂时无法读取本地作业记录。"
            emit("finished", operation=operation, error=error, requires_login=requires_login,
                 receipt=receipt, unconfirmed=unconfirmed)


def main():
    os.umask(0o077)
    if len(sys.argv) == 3 and sys.argv[1] == "--import-grade-dump":
        try:
            with school.lock(school.ROOT, "grades"):
                print(json.dumps(import_grade_dump(school.ROOT, sys.argv[2]), ensure_ascii=False))
        except (school.SyncError, OSError, ValueError, KeyError, TypeError, AttributeError):
            sys.exit("无法导入校宝成绩采集文件。请检查文件所在目录、学期和数据格式。")
        return
    if sys.argv[1:] == ["--snapshot"]:
        print(json.dumps(snapshot(school.ROOT), ensure_ascii=False))
        return
    backend = DesktopBackend()
    for line in sys.stdin:
        try:
            request = json.loads(line)
            if isinstance(request, dict):
                backend.handle(request)
        except (UnicodeError, ValueError):
            emit("finished", operation="unknown", error="应用请求格式异常。")


if __name__ == "__main__":
    try:
        main()
    except KeyboardInterrupt:
        pass
