# get_storage 2.1.1

Source: [published package](https://pub.dev/packages/get_storage/versions/2.1.1), [upstream repository](https://github.com/jonataslaw/get_storage).

The six library files and package manifest retain the upstream API and JSON storage format. The MIT license and copyright notice are preserved in LICENSE.

Local durability changes forward coalesced write completion and errors, keep the queue usable after a Dart Error, flush the primary file before unlocking, await a backup of the same encoded snapshot, and await backup-recovery writes. The package version and SDK constraint remain unchanged; the application's path dependency distinguishes this copy.

The native documents-directory lookup also forwards the platform future directly, removing a redundant try/rethrow wrapper that did not catch asynchronous failures.
