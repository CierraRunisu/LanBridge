#!/bin/sh
# Safe to source from CGI, cron, init, and maintenance scripts.
_LB_ROOT=${ROOT:-${CRASHDIR:-}}
LB_TMPDIR=${LB_TMPDIR:-/tmp/LanBridge};export LB_TMPDIR
if [ -n "$_LB_ROOT" ] && [ -d "$_LB_ROOT/runtime/bin" ];then
 case :$PATH: in *:"$_LB_ROOT/runtime/bin":*) ;;*) PATH="$_LB_ROOT/runtime/bin:$PATH";;esac
 export PATH
 export LB_TMPDIR="${LB_TMPDIR:-/tmp/LanBridge}"
 case $(uname -m) in aarch64|arm64) _LB_ARCH=arm64;;x86_64|amd64) _LB_ARCH=amd64;;*) _LB_ARCH=unsupported;;esac
 if [ -d "$_LB_ROOT/runtime/$_LB_ARCH/lua" ];then
  LUA_PATH="$_LB_ROOT/runtime/$_LB_ARCH/lua/?.lua;$_LB_ROOT/runtime/$_LB_ARCH/lua/?/init.lua"
  LUA_CPATH="$_LB_ROOT/runtime/$_LB_ARCH/lua/?.so"
  export LUA_PATH LUA_CPATH
 fi
fi
[ -f "$_LB_ROOT/scripts/libs/platform.sh" ] && . "$_LB_ROOT/scripts/libs/platform.sh"
unset _LB_ROOT _LB_ARCH
