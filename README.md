# HeartSpace

A private, on-device guided heart meditation for iPhone, focused on self-acceptance.

- **Local AI guide.** A GGUF chat model runs on the phone with [llama.cpp](https://github.com/ggml-org/llama.cpp) and writes the meditation as it goes, one item at a time from your own list.
- **Natural voice.** [Kokoro](https://huggingface.co/hexgrad/Kokoro-82M) runs on the Neural Engine through [FluidAudio](https://github.com/FluidInference/FluidAudio), with the iOS voice as a backup.
- **Conversation.** Talk back with on-device speech recognition, optionally even while the guide is speaking (echo cancellation).
- **Recordings.** Each session is saved as audio with a timed transcript. The player follows along, and tapping a line jumps there.
- **Private.** Everything stays on the iPhone. The only network use is the optional in-app download of the model and voice. Face ID lock is available, and nothing is shown on the lock screen.

## Install

Add this source to AltStore or SideStore:

    https://raw.githubusercontent.com/shotnine/heartspace/main/altstore/source.json

Or download the IPA from [Releases](https://github.com/shotnine/heartspace/releases). Then, in Settings, download the model and the natural voice, and add what you'd like to work with.

## Build

Requires [xtool](https://github.com/xtool-org/xtool).

    ./fetch-llama.sh
    ./build.sh           # bumps the version and builds xtool/HeartSpace-<version>.ipa
    ./release.sh notes.md

## Customizing

The guide's instructions are fully editable in Settings › Guide instructions. You can type them, paste them, or import them from a text file.
