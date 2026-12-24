"""A stand-in Jellyfin server for the simulator walk of the Search page: any search finds 24 movies and 24 shows."""
import json
import re
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlparse

NAMES = ["Alien", "Dune", "Heat", "Arrival", "Blade", "Casino", "Drive", "Fargo", "Gladiator", "Her", "Inception", "Jaws",
         "Klute", "Logan", "Memento", "Nope", "Oldboy", "Parasite", "Quiz", "Ran", "Seven", "Tenet", "Up", "Vertigo"]


def item(i, kind):
    return {"Id": f"{kind}{i}", "Name": f"{NAMES[i % 24]} {i}", "Type": kind, "ProductionYear": 1980 + i, "ImageTags": {},
            "BackdropImageTags": [], "UserData": {"Played": False, "IsFavorite": False}}


def title(name):
    """A title's own page has more to it than its card."""
    kind, number = re.fullmatch(r"([A-Za-z]+)(\d+)", name).groups()
    source = {"Id": name, "Name": "1080p", "Path": "/a.mkv", "Container": "mkv", "Protocol": "File", "MediaStreams": []}
    more = {"Overview": "What happens in it. " * 20, "Genres": ["Drama", "Thriller"], "RunTimeTicks": 72000000000,
            "People": [{"Id": f"Person{i}", "Name": f"Actor {i}", "Role": f"Role {i}", "Type": "Actor"} for i in range(12)]}
    return {**item(int(number), kind), **more, **({"MediaSources": [source]} if kind == "Movie" else {})}


class Handler(BaseHTTPRequestHandler):
    def answer(self, body, code=200):
        data = b"" if body is None else json.dumps(body).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.send_header("Access-Control-Allow-Origin", "*")
        self.send_header("Access-Control-Allow-Headers", "*, Authorization, Content-Type, X-Emby-Authorization, X-Emby-Token")
        self.send_header("Access-Control-Allow-Methods", "*")
        self.end_headers()
        self.wfile.write(data)

    def do_OPTIONS(self):
        self.answer(None, 204)

    def do_POST(self):
        self.rfile.read(int(self.headers.get("Content-Length") or 0))
        if urlparse(self.path).path == "/api/Playlists":
            return self.answer({"Id": "Playlist2"})
        self.answer(None, 204)

    def do_GET(self):
        url = urlparse(self.path)
        path, query = url.path.removeprefix("/api"), parse_qs(url.query)
        nothing = {"Items": [], "TotalRecordCount": 0}
        if path in ("/System/Info/Public", "/System/Info"):
            return self.answer({"Id": "srv", "ServerName": "Test", "Version": "10.10.0", "ProductName": "AIOStreams"})
        if path in ("/Users/Me", "/Users/u1"):
            return self.answer({"Id": "u1", "Name": "Test", "Configuration": {}, "Policy": {}})
        if path == "/Items" and "SearchTerm" in query:
            kind = query.get("IncludeItemTypes", [""])[0].split(",")[0]
            if kind not in ("Movie", "Series"):
                return self.answer(nothing)
            return self.answer({"Items": [item(i, kind) for i in range(24)], "TotalRecordCount": 24})
        if path == "/Items" and query.get("IncludeItemTypes") == ["Playlist"]:
            return self.answer({"Items": [{"Id": "Playlist1", "Name": "Weekend", "Type": "Playlist", "ChildCount": 3}],
                                "TotalRecordCount": 1})
        if path == "/Items" and "Ids" in query:
            asked = [name for name in query["Ids"][0].split(",") if re.fullmatch(r"(Movie|Series)\d+", name)]
            return self.answer({"Items": [title(name) for name in asked], "TotalRecordCount": len(asked)})
        found = re.fullmatch(r"(?:/Users/u1)?/Items/((?:Movie|Series)\d+)", path)
        if found:
            return self.answer(title(found[1]))
        if "Hints" in path:
            hints = [{"Id": f"h{i}", "Name": NAMES[i], "ProductionYear": 1980 + i} for i in range(5)]
            return self.answer({"SearchHints": hints, "TotalRecordCount": 5})
        if "Images" in path:
            return self.answer(None, 404)
        if path.startswith("/DisplayPreferences"):
            return self.answer({"Id": "x", "CustomPrefs": {}})
        return self.answer(nothing)


ThreadingHTTPServer(("127.0.0.1", 8123), Handler).serve_forever()
