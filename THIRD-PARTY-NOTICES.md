# Third-party notices

Room Follow's own code is under the MIT licence, see [LICENSE](LICENSE). These parts come from others.

## WebRTC

The echo removal in `Sources/CEcho/webrtc` is AEC3 from [WebRTC](https://webrtc.org), unchanged.

```
Copyright (c) 2011, The WebRTC project authors. All rights reserved.

Redistribution and use in source and binary forms, with or without
modification, are permitted provided that the following conditions are
met:

  * Redistributions of source code must retain the above copyright
    notice, this list of conditions and the following disclaimer.

  * Redistributions in binary form must reproduce the above copyright
    notice, this list of conditions and the following disclaimer in
    the documentation and/or other materials provided with the
    distribution.

  * Neither the name of Google nor the names of its contributors may
    be used to endorse or promote products derived from this software
    without specific prior written permission.

THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS
"AS IS" AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT
LIMITED TO, THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR
A PARTICULAR PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT
HOLDER OR CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL,
SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT
LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE,
DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY
THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
(INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE
OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
```

```
Additional IP Rights Grant (Patents)

"This implementation" means the copyrightable works distributed by
Google as part of the WebRTC code package.

Google hereby grants to you a perpetual, worldwide, non-exclusive,
no-charge, irrevocable (except as stated in this section) patent
license to make, have made, use, offer to sell, sell, import,
transfer, and otherwise run, modify and propagate the contents of this
implementation of the WebRTC code package, where such license applies
only to those patent claims, both currently owned by Google and
acquired in the future, licensable by Google that are necessarily
infringed by this implementation of the WebRTC code package. This
grant does not include claims that would be infringed only as a
consequence of further modification of this implementation. If you or
your agent or exclusive licensee institute or order or agree to the
institution of patent litigation against any entity (including a
cross-claim or counterclaim in a lawsuit) alleging that this
implementation of the WebRTC code package or any code incorporated
within this implementation of the WebRTC code package constitutes
direct or contributory patent infringement, or inducement of patent
infringement, then any patent rights granted to you under this License
for this implementation of the WebRTC code package shall terminate as
of the date such litigation is filed.
```

## Fourier transform by Takuya Ooura

Comes with WebRTC, in `Sources/CEcho/webrtc/common_audio/third_party/ooura`.

```
http://www.kurims.kyoto-u.ac.jp/~ooura/fft.html
Copyright Takuya OOURA, 1996-2001

You may use, copy, modify and distribute this code for any purpose (include
commercial use) and without fee. Please refer to this package when you modify
this code.
```

## Voice model

Not part of this repository. `build.sh` gets it from Hugging Face and puts it into the app, unchanged. Room Follow uses it
to tell voices apart.

- Model: [WeSpeaker ResNet34-LM](https://huggingface.co/pyannote/wespeaker-voxceleb-resnet34-LM), trained by the
  [WeSpeaker](https://github.com/wenet-e2e/wespeaker) team and packaged by [pyannote](https://github.com/pyannote).
- Core ML version: [FluidInference/speaker-diarization-coreml](https://huggingface.co/FluidInference/speaker-diarization-coreml),
  commit `7eab74f3463c736418d0eb10296261ae581146c9`.
- Licence: [Creative Commons Attribution 4.0](https://creativecommons.org/licenses/by/4.0/).

```bibtex
@inproceedings{Wang2023,
  title = {Wespeaker: A research and production oriented speaker embedding learning toolkit},
  author = {Wang, Hongji and Liang, Chengdong and Wang, Shuai and Chen, Zhengyang and Zhang, Binbin and Xiang, Xu and
    Deng, Yanlei and Qian, Yanmin},
  booktitle = {ICASSP 2023, IEEE International Conference on Acoustics, Speech and Signal Processing (ICASSP)},
  pages = {1--5},
  year = {2023},
  organization = {IEEE},
}
@inproceedings{Bredin23,
  title = {{pyannote.audio 2.1 speaker diarization pipeline: principle, benchmark, and recipe}},
  author = {Bredin, Herv{\'e}},
  booktitle = {Proc. INTERSPEECH 2023},
  pages = {1983--1987},
  doi = {10.21437/Interspeech.2023-105},
  year = {2023},
}
```

## Needed, but not included

[BlackHole](https://github.com/ExistentialAudio/BlackHole) by Existential Audio is the virtual cable that carries your voice
to Claude. It is under the GPL 3.0, and you install it yourself.
