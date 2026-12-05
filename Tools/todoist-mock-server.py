#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 Vorssaint
"""A fake Todoist API v1 for manually exercising the notch Tasks section.

Implements just what the notch needs, in memory: ``GET /api/v1/projects``,
``GET /api/v1/tasks/filter``, ``POST /api/v1/tasks``,
``POST /api/v1/tasks/{id}/close`` and ``POST /api/v1/tasks/{id}/reopen``,
``POST /api/v1/tasks/{id}`` (label updates) and ``POST /api/v1/comments``.
Every request needs ``Authorization: Bearer test-token`` (anything else gets
401) and every request line is printed as ``METHOD path -> status``.

Run it, then point a Developer build at it and connect with ``test-token``:

    python3 Tools/todoist-mock-server.py 8080

    defaults write com.vorssaint.vorssaint-developer notchTasksTodoistBaseURL \\
        http://127.0.0.1:8080/api/v1

Then open Settings in the Developer app, turn the Tasks section on, paste
``test-token`` into the Todoist field and press Connect. The bundle id above
is the Developer app's; use ``defaults`` on the right domain for your build.
Delete the key to point the app back at the real Todoist API.

The server seeds one project ("Work") and two tasks; tasks you add from the
notch appear in the in-memory list. Restarting the script resets everything.
Only the Python standard library is used.
"""

import json
import sys
from http.server import BaseHTTPRequestHandler, HTTPServer
from urllib.parse import urlparse, parse_qs

TOKEN = "test-token"

PROJECTS = [
    {"id": "proj-work", "name": "Work"},
    {"id": "proj-inbox", "name": "Inbox"},
]

TASKS = [
    {
        "id": "task-1",
        "content": "Try the mock server",
        "project_id": "proj-inbox",
        "labels": [],
        "priority": 4,
        "checked": False,
        "added_at": "2026-12-01T10:00:00Z",
        "due": {"date": "2026-12-05", "is_recurring": False, "string": "today"},
    },
    {
        "id": "task-2",
        "content": "Ship the Todoist phase #Work",
        "project_id": "proj-work",
        "labels": [],
        "priority": 1,
        "checked": False,
        "added_at": "2026-12-01T11:00:00Z",
        "due": None,
    },
    {
        "id": "task-3",
        "content": "Review the API design",
        "project_id": "proj-work",
        "labels": ["owner:claude", "state:waiting"],
        "priority": 4,
        "checked": False,
        "added_at": "2026-12-04T10:00:00Z",
        "due": {"date": "2026-12-05", "is_recurring": False, "string": "today"},
    },
    {
        "id": "task-4",
        "content": "Rethink the caching layer",
        "project_id": "proj-work",
        "labels": ["owner:codex", "state:working"],
        "priority": 2,
        "checked": False,
        "added_at": "2026-12-04T11:00:00Z",
        "due": None,
    },
]
NEXT_ID = [5]
COMMENTS = []


def task_view(task):
    view = dict(task)
    view.setdefault("section_id", None)
    view.setdefault("parent_id", None)
    view.setdefault("description", "")
    return view


class Handler(BaseHTTPRequestHandler):
    server_version = "TodoistMock/1"

    def log_message(self, *args):
        pass

    def _send(self, status, body=None):
        print(f"{self.command} {self.path} -> {status}", flush=True)
        payload = json.dumps(body).encode() if body is not None else b""
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(payload)))
        self.end_headers()
        self.wfile.write(payload)

    def _authorized(self):
        return self.headers.get("Authorization") == f"Bearer {TOKEN}"

    def _route(self):
        if not self._authorized():
            self._send(401, {"error": "unauthorized"})
            return
        parsed = urlparse(self.path)
        path = parsed.path
        if self.command == "GET" and path == "/api/v1/projects":
            self._send(200, {"results": PROJECTS, "next_cursor": None})
        elif self.command == "GET" and path == "/api/v1/tasks/filter":
            open_tasks = [t for t in TASKS if not t.get("checked")]
            self._send(200, {"results": [task_view(t) for t in open_tasks],
                             "next_cursor": None})
        elif self.command == "POST" and path == "/api/v1/tasks":
            length = int(self.headers.get("Content-Length", 0))
            try:
                body = json.loads(self.rfile.read(length) or b"{}")
            except (ValueError, OSError):
                self._send(400, {"error": "bad JSON"})
                return
            if not body.get("content"):
                self._send(400, {"error": "content is required"})
                return
            task = {
                "id": f"task-{NEXT_ID[0]}",
                "content": body["content"],
                "project_id": body.get("project_id") or "proj-inbox",
                "labels": body.get("labels") or [],
                "priority": body.get("priority", 1),
                "checked": False,
                "added_at": "2026-12-05T10:00:00Z",
                "due": None,
            }
            if body.get("due_datetime"):
                task["due"] = {"date": body["due_datetime"][:10],
                               "datetime": body["due_datetime"],
                               "is_recurring": False}
            elif body.get("due_date"):
                task["due"] = {"date": body["due_date"],
                               "is_recurring": False}
            NEXT_ID[0] += 1
            TASKS.append(task)
            self._send(200, task_view(task))
        elif self.command == "POST" and path == "/api/v1/comments":
            length = int(self.headers.get("Content-Length", 0))
            try:
                body = json.loads(self.rfile.read(length) or b"{}")
            except (ValueError, OSError):
                self._send(400, {"error": "bad JSON"})
                return
            if not body.get("task_id") or not body.get("content"):
                self._send(400, {"error": "task_id and content are required"})
                return
            comment = {"id": f"comment-{len(COMMENTS) + 1}",
                       "task_id": body["task_id"], "content": body["content"]}
            COMMENTS.append(comment)
            self._send(200, comment)
        elif self.command == "POST" and path.startswith("/api/v1/tasks/"):
            rest = path[len("/api/v1/tasks/"):]
            task_id, _, action = rest.partition("/")
            task = next((t for t in TASKS if t["id"] == task_id), None)
            if task is None:
                self._send(404, {"error": "not found"})
                return
            if action in ("close", "reopen"):
                task["checked"] = action == "close"
                self._send(204)
                return
            if action == "":
                length = int(self.headers.get("Content-Length", 0))
                try:
                    body = json.loads(self.rfile.read(length) or b"{}")
                except (ValueError, OSError):
                    self._send(400, {"error": "bad JSON"})
                    return
                if "labels" not in body:
                    self._send(400, {"error": "labels are required"})
                    return
                task["labels"] = body["labels"]
                self._send(200, task_view(task))
                return
            self._send(404, {"error": "not found"})
        else:
            self._send(404, {"error": "not found"})

    do_GET = _route
    do_POST = _route


if __name__ == "__main__":
    port = int(sys.argv[1]) if len(sys.argv) > 1 else 8080
    server = HTTPServer(("127.0.0.1", port), Handler)
    print(f"Todoist mock on http://127.0.0.1:{port}/api/v1 (token: {TOKEN})",
          flush=True)
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass
