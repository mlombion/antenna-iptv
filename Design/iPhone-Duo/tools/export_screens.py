# Turns the canvas artboards into plain HTML and screenshots them at 3x with headless Chrome.
import re, subprocess, sys, tempfile, shutil, os, pathlib
S = pathlib.Path(sys.argv[1])          # scratchpad/render
SRC = pathlib.Path(sys.argv[2])        # scratchpad/duo/project
CHROME = "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
boards = {"Main": (466, 678), "Stadium": (890, 626), "Tabletop": (626, 890), "Remote": (890, 626),
          "Movies": (890, 626), "WatchTwo": (890, 626), "FaceYou": (626, 890), "FaceThem": (678, 466)}
for name, (w, h) in boards.items():
    s = (SRC / f"{name}.dc.html").read_text()
    s = s.replace('<script src="./support.js"></script>', "")
    s = s.replace("{{accent}}", "#F2B544")
    s = re.sub(r"<sc-if[\s\S]*?</sc-if>", "", s)
    s = re.sub(r"</?(x-dc|helmet)>", "", s)
    s = re.sub(r'<script type="text/x-dc"[\s\S]*?</script>', "", s)
    out = S / "html" / f"{name}.html"
    out.write_text(s)
    prof = tempfile.mkdtemp()
    png = S / "screens" / f"{name}.png"
    subprocess.run([CHROME, "--headless=new", "--disable-gpu", "--hide-scrollbars", "--force-device-scale-factor=3",
                    f"--window-size={w},{h}", "--virtual-time-budget=6000", f"--user-data-dir={prof}",
                    f"--screenshot={png}", out.as_uri()], capture_output=True, timeout=90)
    shutil.rmtree(prof, ignore_errors=True)
    print(name, png.exists() and os.path.getsize(png))
