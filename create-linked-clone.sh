#!/bin/sh
# create-linked-clone.sh
#
# Creates a linked clone (delta disk) of a base VM on a standalone ESXi host.
# Run this script directly on the ESXi host via SSH.
#
# Usage: ./create-linked-clone.sh <base-vm-name> <clone-name>
# Example: ./create-linked-clone.sh Bob-Base-VM Bob-linked-clone-vm-01

# ── Config ──────────────────────────────────────────────────────────────────────
DATASTORE="/vmfs/volumes/Lab_VMs_Datastore"
SNAPSHOT_NAME="linked-base"
# ────────────────────────────────────────────────────────────────────────────────

# ── Parameter validation ─────────────────────────────────────────────────────────
if [ $# -ne 2 ]; then
    echo "Usage: $0 <base-vm-name> <clone-name>"
    echo "Example: $0 Prefix-Base-VM-Name Prefix-Clone-VM-Name"
    echo "Using Prefix is recommended to easily identify related VMs and disks and correlate them with their owner"
    exit 1
fi

BASE_VM="$1"
CHILD_VM="$2"
BASE_DIR="$DATASTORE/$BASE_VM"
CHILD_DIR="$DATASTORE/$CHILD_VM"

# ── Preflight checks ─────────────────────────────────────────────────────────────
if [ ! -d "$BASE_DIR" ]; then
    echo "Error: Base VM directory not found: $BASE_DIR"
    exit 1
fi

if [ ! -f "$BASE_DIR/$BASE_VM.vmx" ]; then
    echo "Error: Base VMX not found: $BASE_DIR/$BASE_VM.vmx"
    exit 1
fi

if [ -d "$CHILD_DIR" ]; then
    echo "Error: Clone directory already exists: $CHILD_DIR"
    exit 1
fi

BASE_VMID=$(vim-cmd vmsvc/getallvms 2>/dev/null | awk -v vm="$BASE_VM" '$0 ~ vm {print $1; exit}')
if [ -z "$BASE_VMID" ]; then
    echo "Error: '$BASE_VM' not found in ESXi inventory"
    exit 1
fi

# ── Helper: get VM power state ───────────────────────────────────────────────────
vm_state() {
    local vmid="$1"
    vim-cmd vmsvc/get.runtime "$vmid" 2>/dev/null \
        | grep powerState \
        | grep -o '"[^"]*"' \
        | sed 's/"//g'
}

# ── Warn if base VM is powered on ───────────────────────────────────────────────
BASE_STATE=$(vm_state "$BASE_VMID")
if [ "$BASE_STATE" = "poweredOn" ]; then
    echo "Warning: Base VM is powered on — snapshot will be crash-consistent."
    echo "         Power it off first for a clean base image."
    echo ""
fi

# ── Snapshot (once; reused for every subsequent child) ───────────────────────────
EXISTING_SNAP=$(vim-cmd vmsvc/snapshot.get "$BASE_VMID" 2>/dev/null | grep "$SNAPSHOT_NAME")
if [ -z "$EXISTING_SNAP" ]; then
    echo "Taking snapshot '$SNAPSHOT_NAME' on $BASE_VM..."
    vim-cmd vmsvc/snapshot.create "$BASE_VMID" "$SNAPSHOT_NAME" "" 0 0 || {
        echo "Error: Snapshot failed"
        exit 1
    }
else
    echo "Reusing existing snapshot '$SNAPSHOT_NAME'"
fi

# ── Locate snapshot VMDK files ───────────────────────────────────────────────────
SNAP_VMDK=$(ls "$BASE_DIR"/*-000001.vmdk 2>/dev/null | head -1)
SNAP_DELTA=$(ls "$BASE_DIR"/*-000001-delta.vmdk \
               "$BASE_DIR"/*-000001-sesparse.vmdk 2>/dev/null | head -1)

if [ -z "$SNAP_VMDK" ]; then
    echo "Error: Snapshot descriptor VMDK not found in $BASE_DIR"
    exit 1
fi
if [ -z "$SNAP_DELTA" ]; then
    echo "Error: Snapshot delta extent not found in $BASE_DIR"
    exit 1
fi

# Preserve the extent suffix (-delta.vmdk or -sesparse.vmdk)
DELTA_EXT="${SNAP_DELTA##*-000001}"
DELTA_FNAME="${CHILD_VM}${DELTA_EXT}"

echo "Cloning '$BASE_VM'  -->  '$CHILD_VM'..."

# ── Build child VMDK (descriptor + extent) ───────────────────────────────────────
mkdir -p "$CHILD_DIR"

cp "$SNAP_VMDK"  "$CHILD_DIR/$CHILD_VM.vmdk"
cp "$SNAP_DELTA" "$CHILD_DIR/$DELTA_FNAME"

NEW_CID=$(hexdump -n 4 -e '"%08x"' /dev/urandom)
# parentCID must exactly match the CID of the parent VMDK — read it directly
PARENT_CID=$(grep "^CID=" "$BASE_DIR/$BASE_VM.vmdk" | cut -d= -f2)

sed -i "s/^CID=.*/CID=$NEW_CID/"                                              "$CHILD_DIR/$CHILD_VM.vmdk"
sed -i "s/^parentCID=.*/parentCID=$PARENT_CID/"                               "$CHILD_DIR/$CHILD_VM.vmdk"
sed -i "s/VMFSSPARSE \".*\"/VMFSSPARSE \"$DELTA_FNAME\"/"                     "$CHILD_DIR/$CHILD_VM.vmdk"
sed -i "s/SESPARSE \".*\"/SESPARSE \"$DELTA_FNAME\"/"                         "$CHILD_DIR/$CHILD_VM.vmdk"
sed -i "s|parentFileNameHint=.*|parentFileNameHint=\"$BASE_DIR/$BASE_VM.vmdk\"|" \
    "$CHILD_DIR/$CHILD_VM.vmdk"

# ── Build child VMX ──────────────────────────────────────────────────────────────
cp "$BASE_DIR/$BASE_VM.vmx" "$CHILD_DIR/$CHILD_VM.vmx"

sed -i "s|fileName = \".*\.vmdk\"|fileName = \"$CHILD_VM.vmdk\"|" "$CHILD_DIR/$CHILD_VM.vmx"
sed -i "s/displayName = .*/displayName = \"$CHILD_VM\"/"           "$CHILD_DIR/$CHILD_VM.vmx"
sed -i '/ethernet.*generated/d'  "$CHILD_DIR/$CHILD_VM.vmx"   # let ESXi assign new MAC
sed -i '/nvram/d'                "$CHILD_DIR/$CHILD_VM.vmx"   # each VM needs its own nvram
sed -i '/checkpoint\./d'         "$CHILD_DIR/$CHILD_VM.vmx"   # drop snapshot memory state refs
sed -i '/snapshot\./d'           "$CHILD_DIR/$CHILD_VM.vmx"   # drop snapshot action refs
sed -i '/vmxstats\.filename/d'   "$CHILD_DIR/$CHILD_VM.vmx"   # drop base VM scoreboard ref

# ── Register child VM ────────────────────────────────────────────────────────────
vim-cmd solo/registervm "$CHILD_DIR/$CHILD_VM.vmx" > /dev/null 2>&1 || {
    echo "Error: Failed to register '$CHILD_VM'"
    exit 1
}

# ── Report ───────────────────────────────────────────────────────────────────────
CHILD_VMID=$(vim-cmd vmsvc/getallvms 2>/dev/null | awk -v vm="$CHILD_VM" '$0 ~ vm {print $1; exit}')
BASE_STATE_FINAL=$(vm_state "$BASE_VMID")
CHILD_STATE=$(vm_state "$CHILD_VMID")

echo ""
echo "══════════════════════════════════════════════════"
echo "  Linked clone created successfully"
echo "══════════════════════════════════════════════════"
printf "  %-10s : %s\n"  "Base VM"    "$BASE_VM"
printf "  %-10s : ID=%-6s  state=%s\n" "" "$BASE_VMID" "$BASE_STATE_FINAL"
printf "  %-10s : %s\n"  "Clone"      "$CHILD_VM"
printf "  %-10s : ID=%-6s  state=%s\n" "" "$CHILD_VMID" "$CHILD_STATE"
echo "──────────────────────────────────────────────────"
printf "  %-10s : %s\n"  "Parent disk" "$BASE_DIR/$BASE_VM.vmdk"
printf "  %-10s : %s\n"  "Delta disk"  "$CHILD_DIR/$DELTA_FNAME"
echo "══════════════════════════════════════════════════"
