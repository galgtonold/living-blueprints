"""A real mouse click (Windows SendInput) on the Import button of the test client's exchange window, with a conflict listed.

The windows and the conflict are made through the test interface; the click itself is the operating system's: the test client's window (found by its
process id, never another Factorio window) is brought to the front and the mouse is moved onto the button and pressed. The checks are on the game's
state afterwards: the click went through the game's own click event to the import (a design "kept both" is there) and the window is gone.

Not part of tools/run_all.py: it takes the mouse and the keyboard focus of the machine for a few seconds.

Usage: python tools/tests/real_click_test.py
"""
import _paths  # noqa: F401,E402 (tools/ and its folders on the path: see tools/_paths.py)
import os
import subprocess
import sys

os.environ.setdefault("LB_INSTANCE", "t")  # its own game, never the sample game

import integration_test as t  # noqa: E402
import player_test as pt  # noqa: E402

# Where the Import button is, as a fraction of the window's client area (measured on a picture of the test client window, 1024 x 768: 672, 513).
IMPORT_BUTTON = (672 / 1024, 513 / 768)
# The share button of the editing panel (the person icon between the tree and the copy buttons), on a picture of the same window.
SHARE_BUTTON = (205 / 1024, 42 / 768)

CLICK = r'''
Add-Type @"
using System; using System.Runtime.InteropServices;
public class W {
  [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr h);
  [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr h, int c);
  [DllImport("user32.dll")] public static extern bool SetCursorPos(int x, int y);
  [DllImport("user32.dll")] public static extern void mouse_event(uint f, uint dx, uint dy, uint d, UIntPtr e);
  [DllImport("user32.dll")] public static extern bool GetClientRect(IntPtr h, out RECT r);
  [DllImport("user32.dll")] public static extern bool ClientToScreen(IntPtr h, ref POINT p);
  [DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
  [StructLayout(LayoutKind.Sequential)] public struct RECT { public int L, T, R, B; }
  [StructLayout(LayoutKind.Sequential)] public struct POINT { public int X, Y; }
}
"@
[W]::SetProcessDPIAware() | Out-Null
$p = Get-Process -Id %(pid)d
$h = $p.MainWindowHandle
[W]::ShowWindow($h, 9) | Out-Null
[W]::SetForegroundWindow($h) | Out-Null
Start-Sleep -Milliseconds 800
$r = New-Object W+RECT
[W]::GetClientRect($h, [ref]$r) | Out-Null
$pt = New-Object W+POINT
$pt.X = [int]($r.R * %(fx)f); $pt.Y = [int]($r.B * %(fy)f)
[W]::ClientToScreen($h, [ref]$pt) | Out-Null
[W]::SetCursorPos($pt.X, $pt.Y) | Out-Null
Start-Sleep -Milliseconds 400
[W]::mouse_event(2, 0, 0, 0, [UIntPtr]::Zero)
Start-Sleep -Milliseconds 80
[W]::mouse_event(4, 0, 0, 0, [UIntPtr]::Zero)
"clicked at $($pt.X),$($pt.Y) in a client of $($r.R)x$($r.B)"
'''


KEYS = CLICK.split('$r = New-Object')[0].replace("[W]::SetForegroundWindow($h) | Out-Null", "[W]::SetForegroundWindow($h) | Out-Null") + '''
Add-Type -Name K -Namespace W2 -MemberDefinition '[DllImport("user32.dll")] public static extern void keybd_event(byte vk, byte scan, uint flags, UIntPtr extra);'
Start-Sleep -Milliseconds 600
[W2.K]::keybd_event(0x11, 0, 0, [UIntPtr]::Zero)
Start-Sleep -Milliseconds 60
[W2.K]::keybd_event(0x5A, 0, 0, [UIntPtr]::Zero)
Start-Sleep -Milliseconds 60
[W2.K]::keybd_event(0x5A, 0, 2, [UIntPtr]::Zero)
[W2.K]::keybd_event(0x11, 0, 2, [UIntPtr]::Zero)
"pressed Ctrl+Z"
'''


def main() -> int:
    with pt.joined_game() as game:
        game.wait_ticks(60)  # (the editing area and the client settle)
        game.call("ensure_character")
        game.call("create_definition", "rc_a")
        game.add_part("rc_a", "a1", "inserter", 0.5, 0.5)
        game.call("rename", "rc_a", "Real click design")
        game.call("keep_export", ["rc_a"])
        game.add_part("rc_a", "a2", "wooden-chest", 1.5, 0.5)
        game.call("gui_click", "lb-exchange", {})
        game.call("exchange_fill_kept")
        game.call("gui_act", "lb-exchange-window", "lb-import-apply", "click")
        t.check("the window lists the conflict", game.call("gui_act", "lb-exchange-window", "lb-import-choice-1", "select", 2).get("count") == 1)
        before = len(game.call("designs_named", "Real click design"))
        pid = int(pt.CLIENT_PID.read_text().strip())
        result = subprocess.run(["powershell", "-NoProfile", "-Command", CLICK % {"pid": pid, "fx": IMPORT_BUTTON[0], "fy": IMPORT_BUTTON[1]}],
                                capture_output=True, text=True)
        print(result.stdout.strip(), result.stderr.strip()[:300])
        done = t.wait_until(lambda: len(game.call("designs_named", "Real click design")) == before + 1, 10)
        t.check("a real click on Import imports, with the choice made in the real drop-down (keep both)", bool(done), game.call("designs_named", "Real click design"))
        t.check("... and the window is gone", game.call("gui_act", "lb-exchange-window", "lb-import-apply", "click").get("error") is not None)

        # A real Ctrl+Z: a design is deleted from the window (the game's undo queue gets the marker) and the real key brings it back.
        game.call("clear_area", 900, 900, 930, 920)
        game.call("place", "transport-belt", 900.5, 900.5, 0)
        gone = game.call("create_design", "Real undo design", 900, 900, 904, 902)["id"]
        game.call("lab_open_player", gone)
        game.call("gui_click", "lb-do-deleditor", {"definition": gone})
        t.check("the design is deleted", game.call("design_info", gone)["exists"] is False)
        result = subprocess.run(["powershell", "-NoProfile", "-Command", KEYS % {"pid": pid, "fx": 0.5, "fy": 0.5}], capture_output=True, text=True)
        print(result.stdout.strip(), result.stderr.strip()[:300])
        back = t.wait_until(lambda: game.call("design_info", gone)["exists"] is True, 10)
        t.check("a real Ctrl+Z brings the deleted design back through the game's undo queue", bool(back), game.call("design_info", gone))

        # A real click on the share button of the editing panel (green when shared): the design becomes shared, then private again.
        game.call("create_definition", "rc_share")
        game.add_part("rc_share", "s1", "inserter", 0.5, 0.5)
        game.call("rename", "rc_share", "Real share design")
        game.call("mp_enforce", True)
        me = game.call("mp_players")[0]["index"]
        game.call("mp_claim", me, "rc_share")
        game.call("gui_click", "lb-open-def", {"definition": "rc_share"})
        game.wait_ticks(60)  # (the editing area and the client settle)
        t.check("the design is private before the click", game.call("mp_sharing", "rc_share")["shared"] is False)
        for expected in (True, False):
            subprocess.run(["powershell", "-NoProfile", "-Command", CLICK % {"pid": pid, "fx": SHARE_BUTTON[0], "fy": SHARE_BUTTON[1]}], capture_output=True, text=True)
            done = t.wait_until(lambda: game.call("mp_sharing", "rc_share")["shared"] is expected, 10)
            t.check(f"a real click on the share button makes it {'shared' if expected else 'private again'}", bool(done), game.call("mp_sharing", "rc_share"))
        game.call("mp_enforce", False)
    return t.summary()


if __name__ == "__main__":
    sys.exit(main())
