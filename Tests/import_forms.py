"""Same exported Tempo settings in the input formats another Mac can supply."""
import io
import json
import struct
import subprocess
import zipfile
import zlib


def rar_file(name, data):
    """A RAR4 'store' member, so fixtures can be generated without a proprietary encoder."""
    def header(kind, flags, fields):
        body = struct.pack("<BHH", kind, flags, 7 + len(fields)) + fields
        return struct.pack("<H", zlib.crc32(body) & 0xffff) + body

    label = name.encode("ascii")
    member = struct.pack("<IIBIIBBHI", len(data), len(data), 3, zlib.crc32(data),
                         0, 20, 0x30, len(label), 0o100600) + label
    return (b"Rar!\x1a\x07\x00" + header(0x73, 0, bytes(6)) +
            header(0x74, 0x8000, member) + data + header(0x7b, 0, b""))


def check_import_forms(ce, run):
    folder = ce.work / "input"
    folder.mkdir()
    backup = ce.work / "settings.json"
    exit_code, _, _ = run("config", "export", "-o", str(backup), "--json")
    if not ce.check("import.export_fixture", exit_code == 0 and backup.is_file()):
        return
    payload = backup.read_bytes()
    (folder / "设置.json").write_bytes(payload)
    (folder / "notes.md").write_text("Keep the original notes.")
    finder = ce.work / "Finder.zip"
    with zipfile.ZipFile(finder, "w") as z:
        z.writestr("配置/设置.json", payload)
        z.writestr("__MACOSX/配置/._设置.json", "resource fork")
        z.writestr("配置/notes.md", "skip me")
    windows = ce.work / "Windows.zip"
    stream = io.BytesIO()
    with zipfile.ZipFile(stream, "w") as z:
        z.writestr("ABCD.json", payload)
    windows.write_bytes(stream.getvalue().replace(b"ABCD.json", "设置.json".encode("gbk")))
    rar = ce.work / "settings.rar"
    rar.write_bytes(rar_file("settings.json", payload))
    seven = ce.work / "settings.7z"
    subprocess.run(["/usr/bin/bsdtar", "--format", "7zip", "-cf", str(seven), "-C", str(folder), "设置.json"],
                   check=True, timeout=10)

    def settings():
        code, body, _ = run("show", "--json")
        return (body or {}).get("settings", {}) if code == 0 else {}

    samples = [("json", backup, "settings.json"), ("folder", folder, "设置.json"),
               ("finder_zip", finder, "配置/设置.json"), ("gbk_zip", windows, "设置.json"),
               ("rar", rar, "settings.json"), ("seven_zip", seven, "设置.json")]
    for kind, path, member in samples:
        run("speed", "2", "--json")
        before = settings()
        code, plan, _ = run("config", "import", str(path), "--dry-run", "--json")
        ce.check("import." + kind + "_preview", code == 0 and (plan or {}).get("included") == [member]
                 and before.get("speed") == 2 and settings() == before
                 # macOS bsdtar folds Finder's AppleDouble into its regular member in seekable ZIPs.
                 # The material users supplied but Tempo cannot import must still be named.
                 and (kind != "finder_zip" or plan.get("skipped") == ["配置/notes.md"]),
                 str(plan)[:500])
        code, body, _ = run("config", "import", str(path), "--yes", "--json")
        ce.check("import." + kind + "_applied", code == 0 and (body or {}).get("imported") and settings().get("speed") == 1.5,
                 str(body)[:500])

    raw = ce.work / "raw"
    raw.mkdir()
    (raw / "网站.txt").write_text("example.org,1.75\nnot a rule\n")
    (raw / "panel.json").write_text(json.dumps({"speed": 2.25, "remote": True}))
    (raw / "not-settings.pdf").write_bytes(b"Unrelated attachment")
    code, body, _ = run("config", "import", str(raw), "--yes", "--json")
    saved = settings()
    ce.check("import.mixed_sources_and_local_permissions", code == 0 and saved.get("rules", {}).get("example.org") == 1.75
             and saved.get("speed") == 2.25 and not saved.get("remote")
             and set((body or {}).get("skipped", ())) == {"网站.txt · 2", "panel.json · remote", "not-settings.pdf"}, str(body)[:500])
    (raw / "conflict.json").write_text('{"speed": 2.5}')
    code, body, _ = run("config", "import", str(raw), "--yes", "--json")
    ce.check("import.conflict_preserves_settings", code == 1 and not (body or {}).get("ok") and settings() == saved)

    # A list saved on Windows, with an address copied from the address bar.
    sites = ce.work / "sites.csv"
    sites.write_bytes(b"https://www.Example.net/,2\r\nnot a rule\r\nexample.edu,3\r\n")
    code, body, _ = run("config", "import", str(sites), "--yes", "--json")
    rules = settings().get("rules", {})
    ce.check("import.windows_list_and_www", code == 0 and rules == {"example.org": 1.75, "example.net": 2, "example.edu": 3}
             and (body or {}).get("skipped") == ["sites.csv · 2"], str((body, rules))[:500])
    # What the panel exports always carries both maps: the sites already here stay, the same site takes the new value.
    panel = ce.work / "panel-export.json"
    panel.write_text(json.dumps({"rules": {"www.example.net": 2.5, "example.com": 4}, "off": {"example.info": True}}))
    first, _, _ = run("config", "import", str(panel), "--yes", "--json")
    panel.write_text(json.dumps({"rules": {}, "off": {"www.example.biz": True}}))
    second, _, _ = run("config", "import", str(panel), "--yes", "--json")
    saved = settings()
    ce.check("import.panel_json_merges_sites", first == second == 0
             and saved.get("rules") == {"example.org": 1.75, "example.net": 2.5, "example.edu": 3, "example.com": 4}
             and saved.get("off") == {"example.info": True, "example.biz": True}, str(saved)[:500])
