# shellcheck shell=bash
# Sourced by every scenario's apply.sh (docs/organizers/implant-names.md). One box's names for the deployed guard and its files, and
# the staging of the deployed copies. Runs on the organizer's laptop only; nothing here is shipped to a box.
#
#   impl_load BOX SCENARIO            sets IMPL_ETC IMPL_VAR IMPL_GROUP IMPL_FLAG IMPL_ENV IMPL_MANIFEST_DIR IMPL_MANIFEST_FILE IMPL_JOURNAL
#                                     IMPL_MARKER IMPL_SHARED_DIR IMPL_SHARED_GUARD IMPL_SUDOERS IMPL_LIB_MOD for this team (TEAM_ID) and box
#   impl_stage_guard OUTDIR           OUTDIR/g.shared (root-owned shared copy) and OUTDIR/<lib_mod>.py (the sample dir's copy)
#   impl_stage_sample SRC OUT         the sample source with this box's names
#   impl_infra_script USER...         the remote script that installs the shared guard, settings, group and journal (users join the group)
#   impl_note_script                  what an ability reads from the sample's .installed marker: shared guard path, manifest file path
IMPL_PY="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/stage-implant.py"
impl_box_of_ip() { [ "$1" = 10.0.30.20 ] && { echo caldera; return; }; case "${1##*.}" in 5) echo dns;; 10) echo web;; 20) echo mysql;; 30) echo samba;; 40) echo mail;; 80) echo mongo;; *) echo "box$1";; esac; }   # by the last octet, so a scenario and the stop script agree on a box whatever it calls it
impl_load() { eval "$(python3 "$IMPL_PY" names --team "${TEAM_ID:-1}" --box "$1" --scenario "$2")"; IMPL_BOX="$1"; IMPL_SC="$2"; }
impl_stage_guard() {
  python3 "$IMPL_PY" guard --team "${TEAM_ID:-1}" --box "$IMPL_BOX" --scenario shared --in "$(dirname "$IMPL_PY")/../sim/guard.py" --out "$1/g.shared"
  python3 "$IMPL_PY" guard --team "${TEAM_ID:-1}" --box "$IMPL_BOX" --scenario "$IMPL_SC" --in "$(dirname "$IMPL_PY")/../sim/guard.py" --out "$1/$IMPL_LIB_MOD.py"
}
impl_stage_sample() { python3 "$IMPL_PY" sample --team "${TEAM_ID:-1}" --box "$IMPL_BOX" --scenario "$IMPL_SC" --in "$1" --out "$2"; }
impl_infra_script() { # $1.. = local users that get the journal group; expects /tmp/<stage>/g.shared and g.env uploaded (STAGE_DIR on the box)
  local u joins=""; for u in "$@"; do joins="$joins
id -u $u >/dev/null 2>&1 && sudo usermod -aG $IMPL_GROUP $u || true"; done
  cat <<SCRIPT
sudo install -d -m 755 $IMPL_SHARED_DIR
sudo install -m 644 $STAGE_DIR/g.shared $IMPL_SHARED_GUARD
sudo install -d -m 755 $IMPL_ETC
sudo install -D -m 644 $STAGE_DIR/g.env $IMPL_ENV
sudo chown root:root $IMPL_ENV
getent group $IMPL_GROUP >/dev/null 2>&1 || sudo groupadd -r $IMPL_GROUP$joins
sudo install -d -m 755 $IMPL_VAR
sudo touch $IMPL_JOURNAL
sudo chown root:$IMPL_GROUP $IMPL_JOURNAL
sudo chmod 620 $IMPL_JOURNAL
sudo chattr +a $IMPL_JOURNAL 2>/dev/null || true
SCRIPT
}
