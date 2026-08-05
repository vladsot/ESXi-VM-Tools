#!/bin/sh
#
# delete-vm.sh
#
# Safely unregister and delete a VM directory on standalone ESXi.
#
# Usage:
#   ./delete-vm.sh <vm-name>
#
# If no VM name is supplied, the script will prompt for one.
#

DATASTORE="/vmfs/volumes/Lab_VMs_Datastore"

# Get VM name
if [ $# -ge 1 ]; then
    VM_NAME="$1"
else
    printf "Enter VM name: "
    read VM_NAME
fi

if [ -z "$VM_NAME" ]; then
    echo "Error: VM name cannot be empty."
    exit 1
fi

# Find VM
MATCHES=$(vim-cmd vmsvc/getallvms 2>/dev/null | grep -F "$VM_NAME")

COUNT=$(echo "$MATCHES" | grep -c .)

if [ "$COUNT" -eq 0 ]; then
    echo "Error: VM '$VM_NAME' not found."
    exit 1
fi

if [ "$COUNT" -gt 1 ]; then
    echo "Error: Multiple VMs matched '$VM_NAME':"
    echo "$MATCHES"
    echo "Please specify the exact VM name."
    exit 1
fi

VMID=$(echo "$MATCHES" | awk '{print $1}')
VM_PATH=$(echo "$MATCHES" | sed 's/^[0-9]*[[:space:]]*//')

VM_DIR="$DATASTORE/$VM_NAME"

echo ""
echo "VM found:"
echo "  VM Name : $VM_NAME"
echo "  VM ID   : $VMID"
echo "  VM Path : $VM_PATH"
echo "  VM Dir  : $VM_DIR"
echo ""

printf "Type 'yes' to permanently delete this VM: "
read CONFIRM

if [ "$CONFIRM" != "yes" ]; then
    echo "Cancelled."
    exit 0
fi

# Attempt power off
STATE=$(vim-cmd vmsvc/power.getstate "$VMID" 2>/dev/null | tail -1)

if [ "$STATE" = "Powered on" ]; then
    echo "Powering off VM..."
    vim-cmd vmsvc/power.off "$VMID" >/dev/null 2>&1

    sleep 3
fi

echo "Unregistering VM..."
vim-cmd vmsvc/unregister "$VMID" >/dev/null 2>&1 || {
    echo "Error: Failed to unregister VM."
    exit 1
}

if [ -d "$VM_DIR" ]; then
    echo "Deleting directory:"
    echo "  $VM_DIR"

    rm -rf "$VM_DIR" || {
        echo "Error: Failed to remove directory."
        exit 1
    }
else
    echo "Warning: VM directory not found:"
    echo "  $VM_DIR"
fi

echo ""
echo "VM '$VM_NAME' successfully removed."

