# Source and scope

Standalone feasibility probe; not part of the ZiVoice application/build.

Protocol, P-256/HKDF/AES-CTR and Apple Opus decoder implementation references:
- OpenBean, https://github.com/imraywang/openbean
- Pinned commit: `c477586394a215b73d0119673e22095907fe865a`
- `Sources/OpenBeanKit/{Crypto,Frame,OpusDecoder}.swift`, `docs/PROTOCOL.md`
- Apache-2.0; license retained in LICENSE.openbean. Crypto.swift and Decoder.swift are modified adaptations: no secret logging, strict sizes, bounded decoding, no playback/storage.
- Independent reference: https://github.com/tacshi/Soundcore/blob/main/PROTOCOL.md (Feishu SDK analysis; not proof of 4.92.3.06 live compatibility).

Baseline observe uses system frameworks only. Recovery additionally reuses the existing
`/opt/homebrew/Cellar/opus/1.6.1/lib/libopus.0.dylib` (SHA256
`98dcd3cc62c6cf913b789051536ab246c56cc163c74bd8b4968ac467ec74b68b`).
No library is installed, downloaded or bundled. Independent ASR reuses the existing
ZiVoice Python/worker/model read-only and communicates through anonymous pipes.
Protocol evidence from other firmware versions remains a hypothesis until actual hardware testing.

Complete refinement is compiled from this checkout's unchanged native Swift files
with the production main.swift excluded. RefinementWorker.swift supplies a private
bounded IPC entry, not the GUI. The already installed bundled llama-server is copied
into the test build and recorded by SHA256; no dependency installation or upgrade.
The production refinement policy, grammar, model integrity and fact validation remain
the implementation source of truth. No cloud credentials or production StateStore are
constructed by the diagnostic entry.
