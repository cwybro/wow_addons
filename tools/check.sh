#!/bin/sh
# Lints and tests the addons. Downloads and builds pinned tools on first use.
set -eu
cd "$(dirname "$0")/.."
T="${WOW_TOOLS:-$PWD/.tools}"
if [ ! -f "$T/ready" ]; then
    rm -rf "$T"; mkdir -p "$T"
    get() { # url sha256 folder
        curl -fsSL -o "$T/$3.tgz" "$1"
        sum=$(shasum -a 256 "$T/$3.tgz" | cut -d' ' -f1)
        [ "$sum" = "$2" ] || { echo "Wrong checksum for $1" >&2; exit 1; }
        mkdir "$T/$3" && tar xzf "$T/$3.tgz" -C "$T/$3" --strip-components 1
    }
    GH=https://github.com
    get https://www.lua.org/ftp/lua-5.1.5.tar.gz 2640fc56a795f29d28ef15e13c34a47e223960b0240e8cb0a82d9b0738695333 lua
    get $GH/lunarmodules/luafilesystem/archive/refs/tags/v1_8_0.tar.gz 16d17c788b8093f2047325343f5e9b74cccb1ea96001e45914a58bbae8932495 lfs
    get $GH/luarocks/argparse/archive/refs/tags/0.7.1.tar.gz d344e49404c3e7b3e7fa4fe6741c106f25909d9b24923cb08dcceda1f9754809 argparse
    get $GH/lunarmodules/luacheck/archive/refs/tags/v1.2.0.tar.gz 8efe62a7da4fdb32c0c22ec1f7c9306cbc397d7d40493c29988221a059636e25 luacheck
    # luacheck needs LuaFileSystem, so compile it into lua
    sed -i.bak -e 's/^static const luaL_Reg lualibs/int luaopen_lfs(lua_State *L);&/' \
        -e 's/{LUA_DBLIBNAME, luaopen_debug},/&{"lfs", luaopen_lfs},/' "$T/lua/src/linit.c"
    rm "$T/lua/src/luac.c" "$T/lua/src/print.c"
    cc -O2 -w -DLUA_USE_POSIX -I"$T/lua/src" -o "$T/lua51" "$T"/lua/src/*.c "$T/lfs/src/lfs.c" -lm
    touch "$T/ready"
fi
L="$T/luacheck/src"
status=0
"$T/lua51" -e "package.loaded.lfs = lfs; package.path = '$L/?.lua;$L/?/init.lua;$T/argparse/src/?.lua'" \
    "$T/luacheck/bin/luacheck.lua" -q addons tests || status=1
"$T/lua51" tests/run.lua || status=1
exit $status
