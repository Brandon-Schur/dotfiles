#Requires AutoHotkey v2.0
#SingleInstance Force

;============================================================
; MISC
;============================================================

; Komorebi workspaces
; Explorer owns win+1..4 before whkd can see them, so handle these here.
; Workspaces: 1,3 on monitor 0 and 2,4 on monitor 1 (key N = workspace N).
#1::Run('"C:\Program Files\komorebi\bin\komorebic.exe" focus-monitor-workspace 0 0', , "Hidden")
#2::Run('"C:\Program Files\komorebi\bin\komorebic.exe" focus-monitor-workspace 1 0', , "Hidden")
#3::Run('"C:\Program Files\komorebi\bin\komorebic.exe" focus-monitor-workspace 0 1', , "Hidden")
#4::Run('"C:\Program Files\komorebi\bin\komorebic.exe" focus-monitor-workspace 1 1', , "Hidden")

#h:: {
    DllCall("PowrProf\SetSuspendState", "Int", 1, "Int", 0, "Int", 0)
}

#+h:: {
    DllCall("PowrProf\SetSuspendState", "Int", 0, "Int", 0, "Int", 0)
}

; send window to next monitor
#^x::Send("#+{Right}")

; remap alt+f4 to alt+shift+z
!+z::
{
    Send "!{F4}"
}

#w::
{
if WinExist("ahk_exe vivaldi.exe")
    WinActivate ; Uses the window found by WinExist
else
    Run "C:\Users\Brandon\AppData\Local\Vivaldi\Application\vivaldi.exe"
return
}

#s::
{
if WinExist("ahk_exe steam.exe")
    WinActivate ; Uses the window found by WinExist
else
    Run "C:\Program Files (x86)\Steam\Steam.exe"
return
}

#x::
{
    if WinExist("ahk_exe Spotify.exe")
        WinActivate "ahk_exe Spotify.exe"
    else
        Run "Spotify.exe"
}

; Win+E -> File Pilot instead of Explorer
#e::
{
    if WinExist("ahk_exe FPilot.exe")
        WinActivate "ahk_exe FPilot.exe"
    else
        Run "C:\Users\Brandon\AppData\Local\Voidstar\FilePilot\FPilot.exe"
}

;============================================================
; END MISC
;============================================================

;============================================================
; Monitor Dimming
;============================================================

; TODO: add monitor dimming here

;============================================================
; END Monitor Dimming
;============================================================

;============================================================
; AOE4
;============================================================

; AoE4 Simple Hotkey Script
;
; See README.md in C:\Users\Brandon\Documents\dotfiles\windows\autohotkey
; for bindings, Logitech button mapping, and maintenance notes.
;
; Logitech:
;   lower thumb button -> F8 (select all idle military)
;   forward side button -> Ctrl (tap alone = smart add)
;   back side button -> MouseX1 (left untouched for AoE4)
;   Esc -> F9

#HotIf WinActive("ahk_exe RelicCardinal.exe")
HotIfWinActive "ahk_exe RelicCardinal.exe" ; #HotIf only applies to :: hotkeys; HotIfWinActive scopes Hotkey() calls

;------------------------------------------------------------
; Space behaves as Shift when held, Space when tapped
;
; - Hold Space: acts as Shift (for shift-queue/shift-modifier use).
; - Tap+release Space with no other key/mouse used: sends Space.
; - Physical Shift is still required for the detach macro.
;------------------------------------------------------------

global SpaceTapPending := false

#InputLevel 1
$*Space::
{
    global SpaceTapPending
    if SpaceTapPending
        return
    SpaceTapPending := true
    Send("{Blind}{Shift Down}")
}

$*Space Up::
{
    global SpaceTapPending
    Send("{Blind}{Shift Up}")
    wasPending := SpaceTapPending
    SpaceTapPending := false
    ; Tap = released Space without using it as a modifier (no other key/mouse).
    if (wasPending && A_PriorKey = "Space") {
        prevLevel := A_SendLevel
        SendLevel(0)
        Send("{Space}")
        SendLevel(prevLevel)
    }
}
#InputLevel 0

; Any mouse click while holding Space means it was used as a modifier.
#HotIf WinActive("ahk_exe RelicCardinal.exe") && GetKeyState("Space", "P")
~*LButton::
~*RButton::
~*MButton::
~*XButton1::
~*XButton2::
{
    global SpaceTapPending
    SpaceTapPending := false
}
#HotIf WinActive("ahk_exe RelicCardinal.exe")

;------------------------------------------------------------
; Backslash behaves as Space
;------------------------------------------------------------

*\::Send("{Space}")

;------------------------------------------------------------
; Ctrl + Number / Ctrl tap
;
; Tap and release Ctrl alone -> SmartAdd() (add selection to
; the last control group).
;
; Hold Ctrl and press multiple numbers:
;   1. Send "/" only on the first number
;   2. Assign selected units to each number pressed
;   3. Reset when Ctrl is released
;
; Any Ctrl combo (number, focus key, mouse click, etc.)
; suppresses the tap action because A_PriorKey will not be
; a Control key on release.
;------------------------------------------------------------

global CtrlGroupsArmed := false
global CtrlTapPending := false

~*LControl::
~*RControl::
{
    global CtrlTapPending
    if !CtrlTapPending
        CtrlTapPending := true
}

~*LControl Up::
~*RControl Up::
{
    global CtrlGroupsArmed, CtrlTapPending
    CtrlGroupsArmed := false

    wasPending := CtrlTapPending
    CtrlTapPending := false

    ; Fire only for a pure Ctrl tap (no other key pressed while held).
    if (wasPending && (A_PriorKey = "LControl" || A_PriorKey = "RControl"))
        SmartAdd()
}

; Any mouse click while holding Ctrl means it's a Ctrl combo, not a tap.
#HotIf WinActive("ahk_exe RelicCardinal.exe") && (GetKeyState("LControl", "P") || GetKeyState("RControl", "P"))
~*LButton::
~*RButton::
~*MButton::
~*XButton1::
~*XButton2::
{
    global CtrlTapPending
    CtrlTapPending := false
}
#HotIf WinActive("ahk_exe RelicCardinal.exe")

CtrlNumberKeys := ["1", "2", "3", "4", "5", "6", "7", "8", "9", "0"]

for key in CtrlNumberKeys
{
    Hotkey("$^" . key, HandleCtrlNumber.Bind(key))
}

HandleCtrlNumber(key, *)
{
    global CtrlGroupsArmed, CtrlTapPending, LastGroup

    ; This is a Ctrl combo, not a tap.
    CtrlTapPending := false

    ; Ctrl+N assigns to group N, so N is now the "last group" too.
    SetLastGroup(key)

    ; Remove from all groups only on the first number
    if (!CtrlGroupsArmed)
    {
        CtrlGroupsArmed := true
        Send("/")
        Sleep(10)
    }

    ; Assign to each requested control group
    Send("^" . key)
}


;------------------------------------------------------------
; Ctrl + Focus Key
;
; Ctrl + A, S, D, F, G:
;   1. Send Ctrl + key
;   2. Wait 20 ms
;   3. Send "." to focus the selected unit
;------------------------------------------------------------

FocusKeys := ["a", "s", "d", "f", "g","q","w"]

for key in FocusKeys
{
    Hotkey("$^" . key, HandleCtrlKey.Bind(key))
}

HandleCtrlKey(key, *)
{
    global CtrlTapPending
    CtrlTapPending := false

    Send("^" . key)
    Sleep(10)
    Send(".")
}

;------------------------------------------------------------
; F10 + Number
;
; Assign selected units to a control group WITHOUT sending "/"
; Disabled: mouse button now sends F10 directly to the game.
;------------------------------------------------------------

; ControlGroupKeys := ["1", "2", "3", "4", "5", "6", "7", "8", "9", "0"]
; 
; for key in ControlGroupKeys
; {
;     Hotkey("F10 & " . key, HandleControlGroup.Bind(key))
; }
; 
; HandleControlGroup(key, *)
; {
;     SetLastGroup(key)
;     Send("^" . key)
; }

;------------------------------------------------------------
; Shift + Middle-click: detach the unit under the cursor
;
; Hover a unit on the battlefield, then press Shift+Middle-click:
;   1. Send "{Click}" is a plain left-click at the cursor. Send
;      temporarily releases the held Shift, so the unit is
;      SELECTED instead of being toggled out of your selection.
;   2. "/" removes the selected unit from ALL control groups.
;   3. Ctrl+6 assigns it to the raid group.
; The detached unit stays selected, ready for a right-click raid
; order. Change RaidGroup below to use a different number.
;
; IMPORTANT: clear the in-game "Shift+MouseMiddle" binding
; ("select all archers on screen") in Age of Empires IV. AHK
; blocks the middle-click, but AoE4 may still see it via RawInput.
;
; Physical Shift only: the Space->Shift remap above will NOT
; trigger this macro.
;------------------------------------------------------------

RaidGroup := 6

#HotIf WinActive("ahk_exe RelicCardinal.exe") && GetKeyState("Shift", "P")
+MButton:: {
    global RaidGroup
    Send("{Click}")            ; select the unit under the cursor
    Sleep(30)
    Send("/")                  ; remove it from every control group
    Sleep(30)
    Send("^" . RaidGroup)      ; assign it to the raid group
}
#HotIf WinActive("ahk_exe RelicCardinal.exe")

;------------------------------------------------------------
; Smart add: adds the current selection to the last control
; group you used, via Alt+N.
;
; Bare numbers, Ctrl+N and F10+N all update LastGroup.
; Tap/release Ctrl alone = smart add (see Ctrl handler above).
; Any Ctrl+number/focus-key/mouse combo cancels the tap.
; F10 is kept as a harmless backup trigger (commented out).
; F8 is passed through to AoE4 for "select all idle military".
; The back side button is left untouched for AoE4's
; "cancel last production item" (MouseX1).
;------------------------------------------------------------

global LastGroup := 1

SetLastGroup(n) {
    global LastGroup
    LastGroup := n
}

TrackGroup(n, *) {
    SetLastGroup(n)
}

for key in ["1", "2", "3", "4", "5", "6", "7", "8", "9", "0"]
{
    Hotkey("~" . key, TrackGroup.Bind(key))
}

SmartAdd() {
    global LastGroup
    Send("!" . LastGroup)
}

; Logitech maps the FORWARD side button (XButton2) to F10.
; To use F10 as a modifier (tap = smart add, hold+number = assign group),
; uncomment the block below and keep the "F10 + Number" section enabled.
; F10::SmartAdd()
;
; If you want the mouse button to send plain F10 to the game, leave the
; F10 hotkey disabled (as it is now). You can also remap the button in
; Logitech software to send XButton2 and use that instead:
; XButton2::SmartAdd()

;============================================================
; END AOE4
;============================================================

HotIfWinActive ; Reset runtime context so later dynamic hotkeys are global

#HotIf
