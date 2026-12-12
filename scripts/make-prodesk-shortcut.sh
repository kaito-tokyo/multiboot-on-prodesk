#!/usr/bin/env bash
# Build a macOS Shortcut: choose from a menu, run a Mac-side script with the choice, show the output.
#   bash scripts/make-prodesk-shortcut.sh os [--no-open]       "ProDesk OS 切り替え"   -> scripts/prodesk-switch
#   bash scripts/make-prodesk-shortcut.sh display [--no-open]  "ProDesk 画面切り替え" -> scripts/prodesk-display
# Writes "scripts/<name>.shortcut" (signed for import) and opens it so Shortcuts imports it.
# The shortcut calls the script in this workspace by absolute path, so edits to the script need no rebuild.
# First run: Shortcuts asks to allow "Run Shell Script" (Settings > Advanced > Allow Running Scripts).
set -euo pipefail

WS=$(cd "$(dirname "$0")/.." && pwd)
case "${1:-}" in
  os) NAME='ProDesk OS 切り替え'; SCRIPT=prodesk-switch ;;
  display) NAME='ProDesk 画面切り替え'; SCRIPT=prodesk-display ;;
  *) sed -n '3,4s/^# \{0,1\}//p' "$0"; exit 2 ;;
esac
OUT="$WS/scripts/$NAME.shortcut"
TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT

python3 -I - "$1" "$WS/scripts/$SCRIPT" "$TMP/unsigned.shortcut" <<'EOF'
import plistlib, sys, uuid
kind, script_path, out = sys.argv[1], sys.argv[2], sys.argv[3]
# label (id): the script gets the id in the parentheses
items = {"os": [
    "Windows (windows)", "Ubuntu (ubuntu)", "Debian 13 trixie (trixie)", "Debian 14 forky (forky)",
    "Fedora 45 (fedora)", "Arch Linux (arch)", "Arch Linux LTS (arch-lts)",
    "Ubuntu 前のカーネル (ubuntu-old)", "Ubuntu GRUB 経由 (ubuntu-grub)", "trixie 前のカーネル (trixie-old)",
    "forky 前のカーネル (forky-old)", "Fedora 前のカーネル (fedora-old)", "状態を見るだけ (status)",
], "display": [
    "ProDesk (dp)", "Mac mini (hdmi1)", "HDMI-2 (hdmi2)", "状態を見るだけ (status)",
]}[kind]
prompt = {"os": "ProDesk をどの OS で再起動しますか？", "display": "モニタにどれを映しますか？"}[kind]
glyph = {"os": 59511, "display": 59476}[kind]
u_list, u_choice, u_shell = (str(uuid.uuid4()).upper() for _ in range(3))
def ref(u, name):
    return {"WFSerializationType": "WFTextTokenAttachment",
            "Value": {"Type": "ActionOutput", "OutputUUID": u, "OutputName": name}}
script = ('id=${1##*(}; id=${id%)}\n'
          f'exec "{script_path}" "$id" 2>&1\n')
plist = {
    "WFWorkflowMinimumClientVersion": 900, "WFWorkflowMinimumClientVersionString": "900",
    "WFWorkflowClientVersion": "2607.0.2",
    "WFWorkflowIcon": {"WFWorkflowIconStartColor": 463140863, "WFWorkflowIconGlyphNumber": glyph},
    "WFWorkflowTypes": ["MenuBar", "QuickActions"], "WFWorkflowInputContentItemClasses": [],
    "WFWorkflowImportQuestions": [], "WFWorkflowHasShortcutInputVariables": False,
    "WFWorkflowActions": [
        {"WFWorkflowActionIdentifier": "is.workflow.actions.list",
         "WFWorkflowActionParameters": {"UUID": u_list, "WFItems": items}},
        {"WFWorkflowActionIdentifier": "is.workflow.actions.choosefromlist",
         "WFWorkflowActionParameters": {"UUID": u_choice, "WFInput": ref(u_list, "List"),
                                        "WFChooseFromListActionPrompt": prompt}},
        {"WFWorkflowActionIdentifier": "is.workflow.actions.runshellscript",
         "WFWorkflowActionParameters": {"UUID": u_shell, "Script": script, "Shell": "/bin/bash",
                                        "InputMode": "as arguments", "Input": ref(u_choice, "Chosen Item")}},
        {"WFWorkflowActionIdentifier": "is.workflow.actions.showresult",
         "WFWorkflowActionParameters": {"Text": {"WFSerializationType": "WFTextTokenString", "Value": {
             "string": "￼", "attachmentsByRange": {"{0, 1}": {
                 "Type": "ActionOutput", "OutputUUID": u_shell, "OutputName": "Shell Script Result"}}}}}},
    ],
}
with open(out, "wb") as f:
    plistlib.dump(plist, f, fmt=plistlib.FMT_BINARY)
EOF

shortcuts sign --mode anyone --input "$TMP/unsigned.shortcut" --output "$OUT"
echo "wrote $OUT"
[ "${2:-}" = --no-open ] || open "$OUT"
