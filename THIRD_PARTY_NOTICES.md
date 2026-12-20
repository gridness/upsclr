# Third-party notices and model attributions

Upsclr v1.0.0 bundles pre-compiled Core ML versions of open-license super-resolution models and uses Apple's Swift Argument Parser.

## Bundled Core ML models

### 1. NomosUni SPAN 2x (`universal-2x`)
- Source: https://huggingface.co/Phips/2xNomosUni_span_multijpg_ldl
- Author: Philip Hofmann (Phhofm)
- License: Creative Commons Attribution 4.0 International (CC-BY-4.0)
- Changes: Converted from PyTorch `.safetensors` to FP16 Core ML `.mlmodelc` with output clamped to `[0, 1]`.

### 2. NomosUni SPAN 4x (`universal-4x`)
- Source: https://huggingface.co/Phips/4xNomosUni_span_multijpg
- Author: Philip Hofmann (Phhofm)
- License: Creative Commons Attribution 4.0 International (CC-BY-4.0)
- Changes: Converted from PyTorch `.safetensors` to FP16 Core ML `.mlmodelc` with output clamped to `[0, 1]`.

### 3. NomosWebPhoto RealPLKSR 4x (`photo-4x`)
- Source: https://huggingface.co/Phips/4xNomosWebPhoto_RealPLKSR
- Author: Philip Hofmann (Phhofm)
- License: Creative Commons Attribution 4.0 International (CC-BY-4.0)
- Changes: Converted from PyTorch `.safetensors` to FP16 Core ML `.mlmodelc` with output clamped to `[0, 1]`.

### 4. HFA2k LUDVAE SPAN 2x (`art-2x`)
- Source: https://huggingface.co/Phips/2xHFA2k_LUDVAE_SPAN
- Author: Philip Hofmann (Phhofm)
- License: Creative Commons Attribution 4.0 International (CC-BY-4.0)
- Changes: Converted from PyTorch `.safetensors` to FP16 Core ML `.mlmodelc` with output clamped to `[0, 1]`.

### 5. Real-ESRGAN Anime 6B 4x (`art-4x`)
- Source: https://github.com/xinntao/Real-ESRGAN
- Author: Xintao Wang (Tencent ARC)
- License: BSD-3-Clause
- Changes: Converted from PyTorch `.pth` to FP16 Core ML `.mlmodelc` with output clamped to `[0, 1]`.

## Libraries

- **swift-argument-parser** (Apache-2.0): https://github.com/apple/swift-argument-parser
- **Sparkle** (MIT): https://github.com/sparkle-project/Sparkle
