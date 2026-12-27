# WASI build

This branch builds curl 8.24.0 as a WebAssembly component for WASI Preview 2
(`wasm32-wasip2`), for the Lodebear sandbox. It is upstream curl plus one
support header in `wasi/` and a few guarded lines in five source files.

## Toolchain

Set `WASI_SDK_PATH` to wasi-sdk 35. Check out `lodebear/wasi-libc` and
`lodebear/openssl-wasm` alongside this repository and build the Preview 2
sysroot with OpenSSL:

```sh
../wasi-libc/build-wasi-libc.sh
../openssl-wasm/build-wasi-sdk.sh
../wasi-libc/install-openssl-wasm.sh
```

The sysroot defaults to `../wasi-libc/sysroot-wasip2`. Export an absolute
`WASI_SYSROOT` for every step to use a different one.

A git checkout has no `configure` script. The first build runs
`autoreconf -fi`, which needs autoconf, automake and libtool. The built-in
manual needs perl. Delete `configure` to run this step again.

The first build also runs `deps/build-deps-wasi.sh`, which downloads zlib from
a pinned release tag and builds it into `deps/wasi`. Delete that directory
after changing the toolchain.

## Build

```sh
WASI_SDK_PATH=/path/to/wasi-sdk ./build-curl-wasi.sh
```

The result is `build-wasip2/src/curl`. The static library is
`build-wasip2/lib/.libs/libcurl.a`. Other settings:

| Variable | Default | Meaning |
| --- | --- | --- |
| `WASI_SYSROOT` | `../wasi-libc/sysroot-wasip2` | Preview 2 sysroot |
| `CURL_BUILD_DIR` | `build-wasip2` | Out-of-tree build directory |
| `JOBS` | `8` | Parallel make jobs |
| `CFLAGS` | `-O2` | Compiler flags |

The build uses autotools and not CMake, as the other ports do. `configure`
needs no toolchain file and no prepared answers: it does not run test programs
in a cross build, and what it assumes instead is right for this sysroot. The
configure step runs once per build directory. Delete the directory after
changing the toolchain, the compiler flags or the configure options.

## What is changed

- `src/tool_operate.c`: curl does not read a `.curlrc` file by itself. The home
  directory of the sandbox can hold downloaded files, and such a file could
  add a proxy or turn off certificate checks. `-K FILE` works. curl reads
  `.netrc` only with `-n`, as upstream does.
- `lib/vdns/hostip6.c`, `lib/cf-ip-happy.c`: the messages for a name or an
  address that the host refuses say "network access denied".
- `lib/cf-socket.c`: an idle connection stays usable on a host that reports a
  socket as readable once more after a read has emptied it.
- `lib/curlx/timeval.c`: the clock does not start at 0, which curl takes for
  "not set".
- `wasi/include/setjmp.h`: an empty header. curl includes `setjmp.h` for a
  name lookup timeout that needs `alarm()`, and the wasi-libc header stops the
  build unless the compiler generates exception handling code.

The build script gives the compiler a copy of `curlver.h` with the release
number and date. Upstream sets them only in the release archive.

## Runtime contract

The component imports only standard WASI 0.2 interfaces: `wasi:cli`,
`wasi:io`, `wasi:clocks`, `wasi:filesystem`, `wasi:sockets` and `wasi:random`.
It needs:

- TCP connections and name lookup for the server;
- certificates in the file that `SSL_CERT_FILE`, `CURL_CA_BUNDLE` or
  `--cacert` names, or in the directory `SSL_CERT_DIR`. curl has no list of its
  own: without one, HTTPS fails with status 60;
- `/dev/null` for `-o /dev/null`;
- a host that supports `wasi:cli/exit.exit-with-code` for the exit statuses.

It supports HTTP/1.1, HTTPS, FTP, FTPS, WebSocket and `file` URLs, and gzip and
deflate responses.

Not available in this build:

- HTTP/2 and HTTP/3: `--http2` stops with status 2. Brotli and zstd responses;
- other protocols, for example SFTP, SMTP, IMAP, LDAP and telnet;
- host names with characters outside ASCII. Write the `xn--` form;
- Unix sockets, and interface names for `--interface`. The Lodebear sandbox also
  refuses a local address or port (`--interface ADDRESS`, `--local-port`);
- FTP in active mode (`--ftp-port`) on a host that does not let a guest listen,
  such as the Lodebear sandbox. The passive mode is the default;
- a time limit for the name lookup: `--connect-timeout` and `--max-time` cannot
  interrupt it. Both work for the rest of the transfer;
- a second transmission of standard input: `-T -` with a redirect or an
  authentication request fails with status 65. Use a file or `-d @-`;
- a password prompt without echo: `-u USER` reads the password from standard
  input. Write `-u USER:PASSWORD`;
- file dates before 1970 for `--remote-time`.

## Test

`wasi/test-curl-wasi.sh` starts a small web server on 127.0.0.1 and runs the
component under the wasmtime CLI. It checks requests and their headers, files,
5 MB in both directions, certificates, connection reuse, `.curlrc`, time
limits, messages and exit statuses. It needs `python3` and `openssl`.

```sh
WASMTIME=/path/to/wasmtime ./wasi/test-curl-wasi.sh
```

The upstream test suite can check the component as well. Configure and build
curl natively in another directory with the same options, build `tests/server`
and `tests/certs` there, and start `runtests.pl` in its `tests` directory with
`-c SCRIPT -vc ../src/curl`, where the script starts the component under
wasmtime. Of the 845 tests that run with `'!flaky' '!libtest' '!unittest'`, 834
pass. Tests 433 and 436 expect an automatic `.curlrc`, 762 a date before 1970
and 1073 a standard input that can go back to its start. The other seven fail
in the native build too: most of them check documentation that is not built.
