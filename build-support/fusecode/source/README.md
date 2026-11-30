# FuseCode Headless

This is the Linux browser client and its V modules from `~/code/fusecode` at
`f4a70fba617d314480536473c07d03e75ecbfb3b`. The source declares the MIT license
in `v.mod`. The two Vinix ISO builders compile this snapshot for the guest so
a clean Vinix checkout can build without a sibling FuseCode checkout.

The Vinix build uses IPv4 loopback by default and generates the access and
pairing credentials with `crypto.rand`. This snapshot keeps the Unix process
launcher used by Headless. Both architecture builds use the target musl
toolchain and include the web page in the executable.

To run the imported tests from this directory:

```sh
v -enable-globals test headless
```
