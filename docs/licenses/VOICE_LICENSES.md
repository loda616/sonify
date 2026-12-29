# Voice model licenses

Sonify's code is GPL-3.0-or-later, but **voice models are not**. The Piper project makes no license grant over voice models; each voice is governed by the license of its training data, named in that voice's `MODEL_CARD`, and voices fine-tuned from another voice can carry obligations from the base voice's data too.

Reference: Piper licensing documentation, https://github.com/OHF-Voice/piper1-gpl (docs/LICENSING.md).

Sonify is a free, non-commercial project. Before redistributing a voice or using its generated audio commercially, read the exact voice's MODEL_CARD and keep that card with the voice files.

## Bundled voice

### Kareem (كريم) — `ar_JO-kareem-medium`

- Language: Arabic (Jordan), male, medium quality, 22,050 Hz
- Source: https://huggingface.co/rhasspy/piper-voices (ar/ar_JO/kareem/medium)
- Training data: arabicttstrain (https://github.com/AliMokhammad/arabicttstrain/)
- Data license: no explicit license stated by the source ("See URL" on the MODEL_CARD). Treat rights as unverified.
- Training: fine-tuned from the Lessac voice, so the Lessac research caveat below may also apply.

## Downloadable voices

### Lessac — `en_US-lessac-medium`

- Language: English (US), female, medium quality, 22,050 Hz
- Source: https://huggingface.co/rhasspy/piper-voices (en/en_US/lessac/medium)
- Training data: Lessac Blizzard 2013 corpus (https://www.cstr.ed.ac.uk/projects/blizzard/2013/lessac_blizzard2013/license.html)
- Data license: research purposes; commercial development, marketing, or sale of voice synthesis products/services based on it is excluded.
- Note: many other Piper voices are fine-tuned from Lessac and inherit this caveat.

### Ryan — `en_US-ryan-medium`

- Language: English (US), male, medium quality, 22,050 Hz
- Source: https://huggingface.co/rhasspy/piper-voices (en/en_US/ryan/medium)
- Training data: Ryan Speech dataset (https://www.kaggle.com/datasets/roholazandie/ryanspeech)
- Data license: CC BY-NC-SA 4.0 — attribution, non-commercial, share-alike (https://creativecommons.org/licenses/by-nc-sa/4.0/)
- Training: fine-tuned from the Lessac voice (older copies) — the Lessac research caveat above may also apply; check the MODEL_CARD shipped with the exact copy in this repository.

Other voices downloaded through Sonify's model catalog keep their own data licenses. Check each voice's MODEL_CARD at the source before use, especially for any commercial purpose.

## In the app

The app should show this attribution to users: an "Open-source licenses" / "About" screen listing each bundled voice, its data license, and its source link, alongside Sonify's GPL license, eSpeak NG (GPL-3.0-or-later), and sherpa-onnx (Apache-2.0). Keep that screen in sync with this file and the NOTICE file.
