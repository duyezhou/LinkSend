from pathlib import Path

gen_dir = Path(r"D:\UniDesk\app\lib\gen")
for f in gen_dir.glob("strings*.g.dart"):
    txt = f.read_text(encoding="utf-8")
    txt = txt.replace("传控 (LinkSend)", "LinkSend")
    txt = txt.replace("传控 · LinkSend", "LinkSend")
    txt = txt.replace("传控", "LinkSend")
    txt = txt.replace("LocalSend", "LinkSend")
    f.write_text(txt, encoding="utf-8")

print("Updated all strings*.g.dart files to LinkSend!")
