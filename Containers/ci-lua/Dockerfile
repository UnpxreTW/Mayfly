# SPDX-FileCopyrightText: 2026 Unpxre (GitHub: UnpxreTW)
# SPDX-License-Identifier: Apache-2.0

# Lua 專案（Lua 5.1 方言）的靜態檢查與測試用 Linux 執行環境：StyLua（格式）、
# selene（lint）、Lua 5.1 與 LuaJIT 直譯器、busted（測試）。最終層不帶編譯工具鏈：
# 需要編譯的 selene 與 busted 的 C 模組都在前面的階段建好再複製過來。

FROM debian:bookworm-slim AS stylua

ARG STYLUA_VERSION=2.7.0
ARG STYLUA_SHA256=c5e4b625c4b2c64ba12b43e3ad762c379c8d61610e144500c29a35547eb83c32

RUN apt-get update \
	&& apt-get install -y --no-install-recommends ca-certificates curl unzip \
	&& rm -rf /var/lib/apt/lists/*

WORKDIR /tmp/tools

# 先對 sha256 再解壓：release 資產是可被重新上傳的，只釘版本號釘不住內容。
RUN curl -fsSL -o stylua.zip "https://github.com/JohnnyMorganz/StyLua/releases/download/v${STYLUA_VERSION}/stylua-linux-aarch64.zip" \
	&& echo "${STYLUA_SHA256}  stylua.zip" | sha256sum -c - \
	&& unzip -q stylua.zip stylua \
	&& install -D -m 0755 stylua /out/stylua

# selene 的 Linux release 資產只有 x86-64，arm64 要從原始碼建。取 crates.io 上的發佈套件：
# 套件本身對 sha256，裡面附的 Cargo.lock 由 --locked 把相依 crate 鎖在固定版本與 checksum 上。
# 建在 bookworm 上，連結到的 glibc 與最終層同一版。
FROM rust:1.100.1-bookworm AS selene

ARG SELENE_VERSION=0.33.0
ARG SELENE_SHA256=e748aa900717bf2a51219c7e48fb9701e85e96198f54752bdb47738dc55f113e

WORKDIR /tmp/selene

RUN curl -fsSL -o selene.crate "https://static.crates.io/crates/selene/selene-${SELENE_VERSION}.crate" \
	&& echo "${SELENE_SHA256}  selene.crate" | sha256sum -c - \
	&& tar -xzf selene.crate \
	&& cargo build --release --locked --manifest-path "selene-${SELENE_VERSION}/Cargo.toml" \
	&& install -D -m 0755 "selene-${SELENE_VERSION}/target/release/selene" /out/selene

# busted 與它的整串相依。luarocks 照相依解析時會抓當下最新的版本，所以每個 rock 都先下載、
# 對 sha256，再以 --deps-mode=none 照相依順序逐個裝，裝進去的就是這裡寫的版本。
# lua-term 與 mediator_lua 在 luarocks.org 上只有 rockspec，原始碼另從 rockspec 寫的網址取。
FROM debian:bookworm-slim AS rocks

RUN apt-get update \
	&& apt-get install -y --no-install-recommends ca-certificates curl gcc libc6-dev liblua5.1-0-dev lua5.1 luarocks unzip \
	&& rm -rf /var/lib/apt/lists/*

WORKDIR /tmp/rocks

RUN set -eu; \
	fetch() { curl -fsSL -o "$1" "$2" && echo "$3  $1" | sha256sum -c -; }; \
	fetch luafilesystem-1.9.0-1.src.rock https://luarocks.org/luafilesystem-1.9.0-1.src.rock 3de68d619f6ad95a27f4728814375447d921305194b7050dee6199057c31282f; \
	fetch penlight-1.15.0-1.src.rock https://luarocks.org/penlight-1.15.0-1.src.rock ba138b8bbc916f42adb5b876c48d254114f416e8867902f8c34fea2788140973; \
	fetch say-1.4.1-3.src.rock https://luarocks.org/say-1.4.1-3.src.rock 90a1c0253ec38d6628007eef0b424d0707d0f3e0442fce478a627111eb02bb07; \
	fetch luassert-1.9.0-1.src.rock https://luarocks.org/luassert-1.9.0-1.src.rock 146a7b2ec8e0cadf7dbca6dc993debcd2090e0e4fdf5c632d9f4ec20670357dd; \
	fetch lua_cliargs-3.0.2-1.src.rock https://luarocks.org/lua_cliargs-3.0.2-1.src.rock a2dfbd3f0236eaf4b0421dbd06a631d92b550335eb263b7283e1161a6e90d92e; \
	fetch luasystem-0.7.1-1.src.rock https://luarocks.org/luasystem-0.7.1-1.src.rock 8c117ec62b223333d8494c5dd2158bffb972ac7cf501ac8d0eb0e856211383ed; \
	fetch dkjson-2.11-1.src.rock https://luarocks.org/dkjson-2.11-1.src.rock ddf3444076d3cf9a63dd797e56cbcf764e0d121de8456bc23a7d7acb4dcb1506; \
	fetch lua-term-0.8-1.rockspec https://luarocks.org/lua-term-0.8-1.rockspec 401fdb79f234a0904805d68cf9afb3b904fc7539347fe6432d0c6ad487a4489c; \
	fetch lua-term-0.08.tar.gz https://github.com/hoelzro/lua-term/archive/0.08.tar.gz 8ff94f390ea9d98c734699373ca3b0ce500d651b2ab1cb8d7d2336fc5b79cded; \
	fetch mediator_lua-1.1.2-0.rockspec https://luarocks.org/mediator_lua-1.1.2-0.rockspec 751debefe0aa00fa93c0ae6371922055289e9948b0231d1430c214118fdb3f3b; \
	fetch mediator_lua-1.1.2-0.tar.gz https://github.com/Olivine-Labs/mediator_lua/archive/v1.1.2-0.tar.gz faf5859fd2081be4e9e4fb8873a2dc65f7eff3fd93d6dd14da65f8e123fcff9b; \
	fetch busted-2.3.0-1.src.rock https://luarocks.org/busted-2.3.0-1.src.rock 4dabcc22c9610a0d7269cfe68318d68ed9a2daaeeddddc0f68b873af9883e72e

RUN set -eu; \
	for rock in luafilesystem-1.9.0-1 penlight-1.15.0-1 say-1.4.1-3 luassert-1.9.0-1 lua_cliargs-3.0.2-1 luasystem-0.7.1-1 dkjson-2.11-1; do \
		luarocks --lua-version=5.1 --tree=/usr/local install --deps-mode=none "${rock}.src.rock"; \
	done; \
	tar -xzf lua-term-0.08.tar.gz; \
	(cd lua-term-0.08 && luarocks --lua-version=5.1 --tree=/usr/local make --deps-mode=none ../lua-term-0.8-1.rockspec); \
	tar -xzf mediator_lua-1.1.2-0.tar.gz; \
	(cd mediator_lua-1.1.2-0 && luarocks --lua-version=5.1 --tree=/usr/local make --deps-mode=none ../mediator_lua-1.1.2-0.rockspec); \
	luarocks --lua-version=5.1 --tree=/usr/local install --deps-mode=none busted-2.3.0-1.src.rock

FROM debian:bookworm-slim

RUN apt-get update \
	&& apt-get install -y --no-install-recommends bash ca-certificates curl git jq lua5.1 luajit tzdata \
	&& rm -rf /var/lib/apt/lists/*

COPY --from=stylua /out/stylua /usr/local/bin/stylua
COPY --from=selene /out/selene /usr/local/bin/selene

# busted 的啟動檔寫死了直譯器（/usr/bin/lua5.1）與 rock 樹的路徑，所以整棵樹照原路徑搬，
# 最終層也裝同一個 lua5.1。LuaJIT 與 Lua 5.1 的 C 模組 ABI 相同，兩個直譯器共用這些模組。
COPY --from=rocks /usr/local/bin/busted /usr/local/bin/busted
COPY --from=rocks /usr/local/share/lua/5.1 /usr/local/share/lua/5.1
COPY --from=rocks /usr/local/lib/lua/5.1 /usr/local/lib/lua/5.1
COPY --from=rocks /usr/local/lib/luarocks /usr/local/lib/luarocks

ENV HOME=/root
WORKDIR /root
CMD ["/bin/bash"]
