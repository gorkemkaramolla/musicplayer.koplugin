#!/bin/sh
set -eu
cd "$(dirname "$0")"
if [ -n "${MUSICPLAYER_LUAJIT:-}" ]; then
    lua=$MUSICPLAYER_LUAJIT
elif [ -x ./luajit ]; then
    lua=./luajit
else
    lua=/mnt/us/koreader/luajit
fi
export LUA_PATH="./?.lua;/mnt/us/koreader/common/?.lua;;"
case "${1:-}" in
    worker) exec "$lua" engine.lua ;;
    *) exec "$lua" control.lua "$@" ;;
esac
