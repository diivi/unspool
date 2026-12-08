# Makes the demo journal the onboarding clips are recorded in.
import os, sys, json, random, datetime, shutil, runpy
root = sys.argv[1]
shutil.rmtree(root, ignore_errors=True)
os.makedirs(root)
sys.argv = ["demo.py", root]
runpy.run_path(os.path.join(os.path.dirname(__file__), "demo.py"))
# Goals with real goal lines (the demo's Habits/ notes move to Goals/ on scan).
shutil.rmtree(os.path.join(root, "Habits"), ignore_errors=True)
g = os.path.join(root, "Goals"); os.makedirs(g, exist_ok=True)
stamp = datetime.datetime(2026, 11, 1, 9).astimezone().isoformat(timespec='seconds')
for name, goal, body in [("Gym", "3 a week", "Any workout counts."), ("Meditate", "daily", "Ten minutes, eyes closed."),
                         ("Running", "8 a month", "Sunday river loop with [[Lena Park]].")]:
    open(os.path.join(g, name + ".md"), "w").write(f"---\ncreated: {stamp}\nupdated: {stamp}\n---\ngoal: {goal}\n\n{body}\n")
# A year of writing for the chart: most days, some heavy ones, a few gaps.
random.seed(7)
days = {}
today = datetime.date(2026, 12, 7)
for i in range(1, 220):
    d = today - datetime.timedelta(days=i)
    if random.random() < 0.78:
        days[d.isoformat()] = random.choice([60, 120, 180, 240, 320, 420, 560, 800])
os.makedirs(os.path.join(root, ".unspool"), exist_ok=True)
json.dump({"version": 1, "days": days}, open(os.path.join(root, ".unspool", "activity.json"), "w"))
# Ticks for the goals over the last weeks, so their charts aren't empty.
for i in range(1, 30):
    d = today - datetime.timedelta(days=i)
    tags = [t for t, p in [("#gym", .45), ("#meditate", .8), ("#running", .3)] if random.random() < p]
    if not tags: continue
    suf = "th" if 10 <= d.day % 100 <= 20 else {1: "st", 2: "nd", 3: "rd"}.get(d.day % 10, "th")
    name = f"{d.day}{suf} {d.strftime('%B')} {d.year}, 21.00"
    line = random.choice(["Slow morning, good coffee.", "Legs are dead, head is clear.", "Quiet day. Got the important thing done.",
                          "Long call with mum.", "Finally cleared the inbox.", "Rain all day, stayed in and read.",
                          "Tried the new place on the corner.", "Early night."])
    st = datetime.datetime(d.year, d.month, d.day, 21).astimezone().isoformat(timespec='seconds')
    open(os.path.join(root, name + ".md"), "w").write(f"---\ncreated: {st}\nupdated: {st}\n---\n{line} {' '.join(tags)}\n")
print("ok", len(os.listdir(root)))
