#!/usr/bin/env bash
# Check group 32: /tmp inode use (CFG-1767) and this user's inotify instances (CFG-1791)
# 2026-12-25 on the Z8: /tmp, a tmpfs of 1,048,576 inodes, hit 100 % twice — pytest basetemps and finished builder
# boxes' clones — and every session's temp writes failed ("No space left on device"). At 80 % or more this puts the
# TMP_INODES line of setup/scripts/tmp-inode-check.sh (the top 3 consumers) into WARNINGS, every session, every
# project. Fails open: no script, a crash or a timeout adds nothing. Below the threshold it costs one df.
# Shared vars used: CONFIG_REPO, WARNINGS

_ti_script="${CONFIG_REPO:-}/setup/scripts/tmp-inode-check.sh"
if [ -f "$_ti_script" ]; then
    _ti_line=$(TMP_INODES_TIMEOUT="${TMP_INODES_TIMEOUT:-3}" \
        timeout -k 1 "${TMP_INODES_CHECK_TIMEOUT:-6}" bash "$_ti_script" 2>/dev/null </dev/null | head -n 1) || _ti_line=""
    case "$_ti_line" in
        TMP_INODES:*) WARNINGS="${WARNINGS:+$WARNINGS | }$_ti_line" ;;
    esac
fi
# CFG-1791: the INOTIFY line of setup/scripts/inotify-check.sh (this user's inotify instances ≥ 80 %), same rules
_ti_script="${CONFIG_REPO:-}/setup/scripts/inotify-check.sh"
if [ -f "$_ti_script" ]; then
    _ti_line=$(INOTIFY_TIMEOUT="${INOTIFY_TIMEOUT:-3}" \
        timeout -k 1 "${TMP_INODES_CHECK_TIMEOUT:-6}" bash "$_ti_script" 2>/dev/null </dev/null | head -n 1) || _ti_line=""
    case "$_ti_line" in
        INOTIFY:*) WARNINGS="${WARNINGS:+$WARNINGS | }$_ti_line" ;;
    esac
fi
unset _ti_script _ti_line
