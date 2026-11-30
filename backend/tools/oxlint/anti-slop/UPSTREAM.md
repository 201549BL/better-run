# Anti-slop provenance

Source repository [dmmulroy/anti-slop](https://github.com/dmmulroy/anti-slop).

The installed files match the [installer assets at `d2a9aea3b896ffcb291a85f2c1301aa2543ad8c8`](https://github.com/dmmulroy/anti-slop/tree/d2a9aea3b896ffcb291a85f2c1301aa2543ad8c8/skills/install-anti-slop/assets/anti-slop) byte for byte. The upstream asset tree is `54b50f11bed7f52ca1948f8802f4df591644762f`. The upstream MIT license from that revision is included beside this file.

Oxlint loads the generic plugin from `index.ts` and the Effect plugin from `effect/index.ts`, relative to this directory. The installer assets have no local rule changes.

The Effect service import rule checks relative project imports. Package aliases are outside its coverage.
