#!/usr/bin/env python3
"""Records Unspool's onboarding clips from the UnspoolTest harness (make harness APP_NAME=UnspoolTest
BUNDLE_ID=com.local.unspooltest), started with UNSPOOL_CLIPS=1 UNSPOOL_QUIET=1 UNSPOOL_HARNESS=$UNSPOOL_CLIPS_WORK/h on a
journal made by mkvault.py. UNSPOOL_CLIPS=1 turns off location, What's Playing, Memories and file picking,
so nothing personal can be recorded. Recording brings UnspoolTest to the front: hands off meanwhile.

  clips.py dry  [names…]   run each clip in the background and snapshot the end (no recording)
  clips.py rec  light|dark [names…]   record for real (UnspoolTest comes to the front)
"""
import os, subprocess, sys, time

# Work folder (harness dir h/, the cap tool, raw recordings). Build cap with: swiftc -O cap.swift -o $UNSPOOL_CLIPS_WORK/captool/cap
S = os.environ.get("UNSPOOL_CLIPS_WORK", "/tmp/unspool-clips")
H = S + "/h"
CAP = S + "/captool/cap"
RAW = S + "/clips/raw"
OUT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..", "Resources", "Onboarding")
os.makedirs(RAW, exist_ok=True)
os.makedirs(OUT, exist_ok=True)


def run(cmds):
    with open(H + "/cmd", "w") as f:
        f.write("\n".join(cmds))
    try:
        os.remove(H + "/done")
    except FileNotFoundError:
        pass
    pid = int(open(H + "/pid").read())
    os.kill(pid, 30)  # SIGUSR1
    for _ in range(400):
        if os.path.exists(H + "/done"):
            break
        time.sleep(0.05)
    try:
        return open(H + "/out").read().strip()
    except FileNotFoundError:
        return ""


SCENES = {
    "text": ["eval sidebar off", "eval winsize 640 360", "eval fontsize 22"],
    "search": ["eval sidebar off", "eval winsize 760 428", "eval fontsize 22"],
    "side": ["eval sidebar on", "eval winsize 720 405", "eval fontsize 20"],
    "chart": ["eval sidebar on", "eval winsize 720 520", "eval fontsize 20"],
    "hello": ["eval sidebar on", "eval winsize 960 480", "eval fontsize 20"],
    "settings": ["eval sidebar off", "eval winsize 640 360"],
}

new = ["key esc", "eval closesettings", "action newEntry:", "wait 0.4"]

CLIPS = {
    "hello": dict(scene="hello", secs=11.5, width=1200,
                  setup=["eval journaltab"] + new,
                  action=["wait 0.6", "slowtype long walk with ", "slowtype @Ma", "wait 0.8", "key return",
                          "slowtype after dinner. the sky did that pink thing again #walks", "wait 2.5"]),
    "write": dict(scene="text", secs=7.5, setup=new,
                  action=["wait 0.6", "slowtype had the best ramen of my life today. the broth was unreal", "wait 1.8"]),
    "name": dict(scene="text", secs=6.5, setup=new + ["type had the best ramen of my life today", "eval savenow", "wait 0.4"],
                 action=["wait 0.8", "action renameCurrent:", "wait 0.8", "slowtype Ramen day", "wait 0.5", "key return", "wait 2"]),
    "tags": dict(scene="text", secs=5.5, setup=new + ["type ramen with Zoe after work"],
                 action=["wait 0.6", "slowtype  #food #friday", "wait 2.2"]),
    "links": dict(scene="text", secs=6.5, setup=new + ["type booked the flights for "],
                  action=["wait 0.5", "slowtype [[Lis", "wait 1.1", "key return", "wait 0.4", "slowtype today", "wait 2"]),
    "people": dict(scene="text", secs=6.5, setup=new + ["type long walk with "],
                   action=["wait 0.5", "slowtype @Ma", "wait 1.1", "key return", "wait 0.4", "slowtype by the river", "wait 2"]),
    "memories": dict(scene="text", secs=12.5, setup=new + ["type sunday reset. slept in, long breakfast."],
                     action=["wait 0.4", "eval menu plus down,down,down,down,esc", "wait 2.6",
                             "eval insertplace 38.7069 -9.1458 Time Out Market, Lisbon", "wait 1.4",
                             "slowtype feeling good #mood/pleasant ", "key esc", "wait 2"]),
    "paste": dict(scene="search", secs=10, setup=new + ["type stuff to watch before the trip", "key return"],
                  action=["wait 0.6", "eval pastelink https://www.youtube.com/watch?v=jNQXAC9IVRw", "wait 3.4",
                          "eval pastelink https://en.wikipedia.org/wiki/Lisbon", "wait 4"]),
    "goals": dict(scene="side", secs=8, setup=["key esc", "eval closesettings", "url unspool://open?name=Gym", "wait 0.4", "eval goalstab"],
                  action=["wait 0.6", "action newHabit:", "wait 0.8", "slowtype Read 12 this year", "wait 0.5", "key return", "wait 2.5"]),
    "chart": dict(scene="chart", secs=12, crop="chart",
                  setup=["key esc", "eval closesettings", "eval chartjournal", "eval journaltab", "url unspool://open?name=Flight%20Booked", "wait 0.4"],
                  action=["wait 0.6", "eval clickday 2", "wait 1.2", "eval clickday 9", "wait 1.2",
                          "eval chartview mood", "wait 2.4",
                          "eval chartview habit:Gym", "wait 2.4",
                          "eval chartview journal", "wait 1.4"]),
    "search": dict(scene="search", secs=6.5, setup=new,
                   action=["wait 0.5", "action quickOpen:", "wait 0.8", "slowtype lis", "wait 1.2", "key return", "wait 2"]),
    "format": dict(scene="text", secs=7, setup=new + ["type long walk after dinner. the sky did that pink thing again"],
                   action=["wait 0.6", "dblclick pink", "wait 1.2", "action formatBold:", "wait 1.0", "dblclick dinner", "wait 1.0",
                           "action formatItalic:", "wait 1.0", "key down", "wait 1.2"]),
    "settings": dict(scene="settings", secs=6.5, window="settings",
                     setup=["key esc", f"settings 2 {S}/clips/set.png", "wait 0.6"],
                     action=["wait 0.6", "eval swatch Blue", "wait 0.9", "eval swatch Green", "wait 0.9", "eval swatch Pink",
                             "wait 0.9", "eval swatch Orange", "wait 0.9", "eval swatch Violet", "wait 1.2"]),
}


def window_id(clip):
    if clip.get("window") == "settings":
        return run(["eval setwin"]).split()[0]
    return run(["eval winnum"])


def crop_for(clip):
    if clip.get("crop") != "chart":
        return None
    # The chart, its "Journal ⌄" title above and the streak line under it, with a little room.
    x, y, w, h = map(int, run(["eval chartframe"]).split())
    return (x - 12, y - 27, w + 20, h + 27 + 25)


def encode(name, theme, clip, crop):
    raw = f"{RAW}/{name}-{theme}.mov"
    out = f"{OUT}/{name}-{theme}.mp4"
    width = clip.get("width", 640)
    vf = []
    # macOS draws a "being recorded" pill over the window buttons: cover it with the window's own
    # background (sampled just right of it), so the clip shows a clean, buttonless corner.
    if clip.get("crop") != "chart":
        probe = f"{RAW}/probe.png"
        subprocess.run(["ffmpeg", "-y", "-loglevel", "error", "-ss", "1", "-i", raw, "-frames:v", "1", probe], check=True)
        from PIL import Image
        r, g, b = Image.open(probe).convert("RGB").getpixel((200, 20))
        vf.append(f"drawbox=x=0:y=0:w=190:h=86:color=0x{r:02x}{g:02x}{b:02x}:t=fill")
    if crop:
        x, y, w, h = crop
        vf.append(f"crop={w*2}:{h*2}:{x*2}:{y*2}")
    vf.append(f"scale={width}:-2:flags=lanczos")
    vf.append("fps=30")
    cmd = ["ffmpeg", "-y", "-loglevel", "error", "-ss", "0.5", "-i", raw, "-vf", ",".join(vf),
           "-c:v", "libx264", "-preset", "slow", "-crf", "23", "-pix_fmt", "yuv420p", "-an", "-movflags", "+faststart", out]
    subprocess.run(cmd, check=True)
    return out


def main():
    mode = sys.argv[1]
    if mode == "dry":
        names = sys.argv[2:] or list(CLIPS)
        for name in names:
            clip = CLIPS[name]
            run(SCENES[clip["scene"]] + clip["setup"])
            run(clip["action"] + ["wait 0.5"])
            for f in os.listdir(S + "/clips"):
                if f.startswith(f"dry-{name}-"):
                    os.remove(f"{S}/clips/{f}")
            run([f"snapall {S}/clips/dry-{name}"])
            print(name, "crop", crop_for(clip))
        return
    if mode == "encode":
        for theme in ("light", "dark"):
            for name in sys.argv[2:] or list(CLIPS):
                clip = CLIPS[name]
                if os.path.exists(f"{RAW}/{name}-{theme}.mov") and name != "chart":
                    print(name, theme, "->", encode(name, theme, clip, None))
        return
    theme = sys.argv[2]
    names = sys.argv[3:] or list(CLIPS)
    run([f"eval theme {theme}", "eval front"])
    time.sleep(0.8)
    for name in names:
        clip = CLIPS[name]
        run(SCENES[clip["scene"]] + clip["setup"])
        time.sleep(0.5)
        crop = crop_for(clip)
        wid = window_id(clip)
        pid = open(H + "/pid").read().strip()
        rec = subprocess.Popen([CAP, "rec", pid, wid, str(clip["secs"]), f"{RAW}/{name}-{theme}.mov"],
                               stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
        time.sleep(0.9)
        run(clip["action"])
        out = rec.communicate()[0]
        if "err" in out or "no app" in out:
            print(name, "FAILED", out.strip())
            continue
        print(name, "->", encode(name, theme, clip, crop))


main()

