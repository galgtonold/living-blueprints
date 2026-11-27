"""Drives the game in Windows Sandbox like a player: real mouse, keyboard and screenshots.

The sandbox is started once (`python tools/sandbox.py start`) and kept; every later call reuses it
and the running game. Screenshots land in .itest/sandbox-out/ (shared with the sandbox).

  python tools/sandbox.py start            start the sandbox and open a session window
  python tools/sandbox.py launch           copy the mod in and start the game
  python tools/sandbox.py shot NAME        screenshot to .itest/sandbox-out/NAME.png
  python tools/sandbox.py click X Y [right]   / move X Y / drag X1 Y1 X2 Y2 / scroll X Y N
  python tools/sandbox.py key "{ESC}"   / log / info / kill / stop
  python tools/sandbox.py ensure           start the sandbox only if none is usable (cheap when one is)
  python tools/sandbox.py status           is a sandbox up, is the game running
  python tools/sandbox.py ref NAME X1 Y1 X2 Y2 [SHOT]   store a crop of a screenshot as reference NAME
  python tools/sandbox.py find NAME        where reference NAME is on screen now (centre x y, score)
  python tools/sandbox.py click-ref NAME   click the centre of reference NAME   (wait-ref NAME [seconds])
  python tools/sandbox.py refs             the stored references
(`lua` types a console command and is unreliable; prefer the test interface from the host.)
Full guide: tools/TESTING.md

A new game waits behind the freeplay welcome tip until Tab is pressed; that first Tab can also open
the map, in which case a second Tab closes it. Screenshots are 2032x1111.
"""
import pathlib
import shutil
import subprocess
import sys
import time

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
ROOT = pathlib.Path(__file__).resolve().parent.parent
OUT = ROOT / ".itest" / "sandbox-out"
MODS = ROOT / "tools" / "sandbox" / "mods"
FACTORIO = r"C:\Program Files (x86)\Steam\steamapps\common\Factorio"

CONFIG = (
    "<Configuration><VGpu>Enable</VGpu><Networking>Disable</Networking><MappedFolders>"
    f"<MappedFolder><HostFolder>{FACTORIO}</HostFolder><SandboxFolder>C:\\factorio</SandboxFolder><ReadOnly>true</ReadOnly></MappedFolder>"
    f"<MappedFolder><HostFolder>{ROOT / 'tools' / 'sandbox'}</HostFolder><SandboxFolder>C:\\scripts</SandboxFolder><ReadOnly>true</ReadOnly></MappedFolder>"
    f"<MappedFolder><HostFolder>{OUT}</HostFolder><SandboxFolder>C:\\out</SandboxFolder><ReadOnly>false</ReadOnly></MappedFolder>"
    "</MappedFolders></Configuration>"
)


def wsb(*args, check=True):
    return subprocess.run(["wsb", *args], capture_output=True, text=True, check=check)


def running_id():
    ids = [line.strip() for line in wsb("list", check=False).stdout.splitlines() if line.strip()]
    return ids[0] if ids else None


def session_ready(sandbox_id) -> bool:
    result = wsb("exec", "--id", sandbox_id, "-r", "ExistingLogin", "-c", "cmd /c echo ok", check=False)
    return "code: 0" in result.stdout


def ensure():
    """The id of a usable sandbox: the running one when its session answers, a new one otherwise.
    The sandbox is kept between tasks (booting costs about a minute); stop it only when asked."""
    sandbox_id = running_id()
    if sandbox_id and session_ready(sandbox_id):
        return sandbox_id
    return start()


def start():
    OUT.mkdir(parents=True, exist_ok=True)
    sandbox_id = running_id()
    if not sandbox_id:
        text = wsb("start", "--config", CONFIG).stdout
        sandbox_id = text.split("Id:")[1].split()[0]
    # A session window gives the sandbox a logged-in desktop, which input and screenshots need.
    subprocess.Popen(["wsb", "connect", "--id", sandbox_id])
    for _ in range(40):
        result = wsb("exec", "--id", sandbox_id, "-r", "ExistingLogin", "-c", "cmd /c echo ok", check=False)
        if "code: 0" in result.stdout:
            return sandbox_id
        time.sleep(5)
    raise RuntimeError("the sandbox session did not come up")


def ctl(*args):
    sandbox_id = running_id()
    if not sandbox_id:
        raise RuntimeError("no sandbox is running; run `python tools/sandbox.py start`")
    command = "powershell -ExecutionPolicy Bypass -File C:\\scripts\\ctl.ps1 " + " ".join(f'"{a}"' for a in args)
    result = wsb("exec", "--id", sandbox_id, "-r", "ExistingLogin", "-c", command, check=False)
    return result.stdout + result.stderr


def shot(name="_find"):
    ctl("shot", name)
    path = OUT / f"{name}.png"
    for _ in range(20):
        if path.exists():
            break
        time.sleep(0.25)
    return path


def locate(name, timeout=0.0):
    """Centre of the stored reference on screen (retrying for up to timeout seconds) and its score."""
    import sandbox_find
    deadline = time.time() + timeout
    while True:
        position, score = sandbox_find.find(name, shot())
        if position or time.time() >= deadline:
            return position, score
        time.sleep(1)


def lua(code):
    """Runs a Lua command through the in-game console (this disables achievements for that game)."""
    escaped = "".join("{" + ch + "}" if ch in "+^%~(){}[]" else ch for ch in "/c " + code)
    ctl("key", "{ENTER}")
    ctl("key", escaped)
    ctl("key", "{ENTER}")


def stage_mod():
    source = ROOT / "dist" / "2.1" / "living-blueprints_0.1.0"
    shutil.rmtree(MODS, ignore_errors=True)
    shutil.copytree(source, MODS / "living-blueprints_0.1.0")
    # Small test-only mods that set a game up for a picture (tools/sandbox/extra_mods).
    extra = ROOT / "tools" / "sandbox" / "extra_mods"
    if extra.exists():
        for folder in extra.iterdir():
            shutil.copytree(folder, MODS / folder.name)
    # Informatron (the in-game help), when it was unpacked to .itest/informatron_src, so the help pages can be seen.
    help_mod = ROOT / ".itest" / "informatron_src" / "informatron_0.5.0"
    if help_mod.exists():
        shutil.copytree(help_mod, MODS / "informatron_0.5.0")


def main(argv):
    command = argv[1] if len(argv) > 1 else ""
    if command == "start":
        print(start())
    elif command == "ensure":
        print(ensure())
    elif command == "status":
        sandbox_id = running_id()
        print(f"sandbox: {sandbox_id or 'not running'}")
        if sandbox_id:
            ctl("info")
            info = OUT / "info.txt"
            print(info.read_text() if info.exists() else "no info")
    elif command == "launch":
        ensure()
        stage_mod()
        print(ctl("launch"))
    elif command == "ref":
        import sandbox_find
        source = pathlib.Path(argv[7]) if len(argv) > 7 else shot()
        print(sandbox_find.save_ref(argv[2], source, [int(v) for v in argv[3:7]]))
    elif command == "find":
        position, score = locate(argv[2])
        print(f"{position[0]} {position[1]} (score {score:.3f})" if position else f"not found (best score {score:.3f})")
        return 0 if position else 1
    elif command == "click-ref":
        position, score = locate(argv[2])
        if not position:
            print(f"'{argv[2]}' is not on screen (best score {score:.3f})")
            return 1
        print(ctl("click", position[0], position[1], *argv[3:]))
    elif command == "wait-ref":
        position, score = locate(argv[2], float(argv[3]) if len(argv) > 3 else 15.0)
        print(f"{position[0]} {position[1]}" if position else "timeout")
        return 0 if position else 1
    elif command == "refs":
        import sandbox_find
        print("\n".join(sandbox_find.known()) or "none")
    elif command == "lua":
        lua(" ".join(argv[2:]))
    elif command == "stop":
        sandbox_id = running_id()
        if sandbox_id:
            wsb("stop", "--id", sandbox_id, check=False)
    elif command in ("shot", "move", "click", "key", "kill", "info", "log", "drag", "scroll"):
        print(ctl(command, *argv[2:]))
    else:
        print(__doc__)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
