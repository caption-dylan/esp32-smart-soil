# Monocypher

Unmodified source from Monocypher 4.0.2, commit
0d85f98c9d9b0227e42cf795cb527dff372b40a4.
https://github.com/LoupVaillant/Monocypher/tree/0d85f98c9d9b0227e42cf795cb527dff372b40a4

The optional Ed25519 module is used for RFC 8032 signatures compatible with Go crypto/ed25519. See LICENCE.md and source headers. Vendored instead of the earlier large precomputed-table implementation to limit static memory and avoid network dependencies for this library.
