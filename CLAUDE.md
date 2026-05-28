# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Project overview

Shell scripts for managing VMs on a **standalone ESXi host without vCenter**. Scripts run directly on the ESXi host via SSH (BusyBox ash shell). The operator's workstation is Linux; `govc` is used from there for read-only queries where possible, but any operation that requires cloning or disk manipulation runs on the ESXi host via SSH.

## Environment

- **ESXi host**: standalone (no vCenter) — `CloneVM` vSphere API is unavailable
- **Shell on ESXi**: BusyBox ash — `tr` is not available; use `sed` instead
- **Datastore**: `/vmfs/volumes/Lab_VMs_Datastore`
- **govc** (from Linux workstation): `GOVC_URL`, `GOVC_USERNAME`, `GOVC_PASSWORD`, `GOVC_INSECURE=1`

## Deploying and running scripts

```bash
# Copy script to ESXi host and run
scp <script>.sh root@<esxi-host>:/tmp/
ssh root@<esxi-host> "chmod +x /tmp/<script>.sh && /tmp/<script>.sh <args>"
```

## Linked clone architecture

`create-linked-clone.sh` implements linked clones without vCenter by directly manipulating VMDK descriptors and VMX files on the ESXi host:

```
BaseVM.vmdk  (read-only parent, locked by snapshot)
BaseVM-flat.vmdk  (base disk data)
    ├── BaseVM-000001-sesparse.vmdk  (snapshot delta — base VM uses this)
    ├── ChildVM-1-sesparse.vmdk      (child 1 delta)
    └── ChildVM-2-sesparse.vmdk      (child 2 delta)
```

**Flow:**
1. Snapshot the base VM once (locks `BaseVM.vmdk` as immutable parent; creates `-000001` delta)
2. For each child: copy the snapshot descriptor + nearly-empty delta extent, then patch both files
3. Register the child VMX with `vim-cmd solo/registervm`

**Critical VMDK descriptor fields** that must be correct for ESXi to follow the chain:
- `parentCID` — must exactly match `CID=` from `BaseVM.vmdk` (read directly, don't assume the copied value is right)
- `parentFileNameHint` — must be an **absolute path** (e.g. `/vmfs/volumes/Lab_VMs_Datastore/BaseVM/BaseVM.vmdk`); relative paths cause "A required file was not found" on power-on
- Extent keyword is `SESPARSE` on ESXi 6.5+ (seSparse format) or `VMFSSPARSE` on older hosts — the script handles both

**VMX lines stripped from the child** to avoid stale references: `ethernet.*generated`, `nvram`, `checkpoint.*`, `snapshot.*`, `vmxstats.filename`

## ESXi CLI reference

```sh
vim-cmd vmsvc/getallvms                          # list all VMs with their IDs
vim-cmd vmsvc/get.runtime <vmid>                 # power state and runtime info
vim-cmd vmsvc/snapshot.create <vmid> "name" "" 0 0
vim-cmd vmsvc/snapshot.get <vmid>                # list snapshots
vim-cmd solo/registervm /vmfs/volumes/.../vm.vmx # register a VM from VMX path
```
