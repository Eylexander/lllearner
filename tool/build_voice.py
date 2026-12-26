"""Builds the downloadable Taiwan Mandarin voice for the example sentences of assets/dict.db: one Ogg
Opus clip each, spoken by BreezyVoice (MediaTek Research, Apache-2.0).

Sentences only: in the pilot BreezyVoice was unreliable on isolated words, most of all on single
characters (at best 32 of 40 recognised, 28-30 of 40 heard with their tone).

Output: sentences.db, with clips(key, ogg), key 'man:<sentence>', and meta(key, value). A clip the
speech recogniser doesn't hear as its text, after TRIES attempts, is left out (the app falls back on
the phone's voice). log.jsonl has every attempt; nothing here checks the tones, so listen to a
sample. Runs resume: clips already in the database are skipped, missing ones get new attempts.

Reference voice (BreezyVoice copies a speaker): not a recording but REF_TEXT read by another
published synthetic voice, huggingface.co/MediaTek-Research/vits-mr-20250709 (Apache-2.0).

Readings: the deck's are passed as tags, 好[:ㄏㄠ3], neutral tone 5, only where the model could
get them wrong (see tagged). The third-tone sandhi, and 一/不 when the deck gives their dictionary
tone, are left to the model.

Runs in a container (Python 3.10, NVIDIA GPU), without network. In one work directory:
  repo/     git clone https://github.com/mtkresearch/BreezyVoice            (d592c9d)
  weights/  breezy/: huggingface.co/MediaTek-Research/BreezyVoice           (e33b502)
            ref/: lexicon.txt, tokens.txt, vits-mr-20250709.onnx of the reference voice
            asr/: sense.onnx, sense-tokens.txt = model.int8.onnx, tokens.txt of
                  huggingface.co/csukuangfj/sherpa-onnx-sense-voice-zh-en-ja-ko-yue-2024-07-17
  out/      sentences.db, reference.wav, log.jsonl
Image: python:3.10-slim-bookworm, ffmpeg, torch==2.3.1 torchaudio==2.3.1 (cu121), and
  openai-whisper==20240930 HyperPyYAML==1.2.2 ruamel.yaml<0.18 onnxruntime==1.18.1 conformer==0.3.2
  diffusers==0.32.0 transformers==4.44.2 huggingface_hub==0.27.0 omegaconf==2.3.0 hydra-core==1.3.2
  lightning==2.2.4 rich==13.7.1 gdown==5.1.0 wget==3.2 matplotlib==3.7.5 librosa==0.10.2
  pyarrow==17.0.0 soundfile==0.12.1 numpy==1.26.4 dragonmapper==0.2.7
  opencc-python-reimplemented==0.1.7 sherpa-onnx==1.12.40

Usage:
  docker run --rm --gpus all --network none -v <work>:/work -v <repo>:/app:ro <image> \\
    python /app/tool/build_voice.py --self-check | --pilot | --limit N | (nothing: everything)
"""

import argparse
import json
import os
import re
import sqlite3
import subprocess
import sys
import time
import zlib
from collections import defaultdict

sys.path[:0] = ['/work/repo', '/work/repo/third_party/Matcha-TTS']
from mandarin import zhuyin  # noqa: E402
from utils.word_utils import char2phn  # noqa: E402  (BreezyVoice's readings, the usual one first)

DICT, WEIGHTS, OUT = '/app/assets/dict.db', '/work/weights', '/work/out'
RATE = 22050  # BreezyVoice's output
TRIES = 4
REF_TEXT = '大家好，今天天氣很好，我們一起去公園散步，然後坐下來喝一杯熱茶，慢慢聊天。'
META = {
    'version': '1',
    'lang': 'man',
    'credits': 'Synthetic voice: BreezyVoice, MediaTek Research; reference voice: vits-mr-20250709, MediaTek '
               'Research. Sentences: Tatoeba.',
    'licence': 'Voice models: Apache-2.0. Sentence texts: CC BY 2.0 FR.',
}
PILOT_SENTENCES = 20

TONES = {'ˊ': '2', 'ˇ': '3', 'ˋ': '4'}
HAN = re.compile('[一-鿿]')


def tag(syllable):
    """The deck's zhuyin 'ㄏㄠˇ', '˙ㄉㄜ' in BreezyVoice's notation: 'ㄏㄠ3', 'ㄉㄜ5'."""
    syllable = syllable.replace('ㄧㄚˊi', 'ㄧㄞˊ')  # 崖 yái, which dragonmapper can't write
    if syllable[0] == '˙' or syllable == 'ㄦ':  # ㄦ alone: the erhua suffix, untoned in the deck
        return syllable.lstrip('˙') + '5'
    return syllable[:-1] + TONES[syllable[-1]] if syllable[-1] in TONES else syllable + '1'


def tagged(text, readings):
    """[text] with a tag on the characters whose reading (None: unsure, never tagged) isn't the
    model's usual one. 一/不 only when the deck applies the sandhi: tagging their dictionary tone
    would forbid it."""
    out, readings = '', iter(readings)
    for c in text:
        out += c
        if HAN.match(c):
            r = next(readings)
            if r and (r not in ('ㄧ1', 'ㄅㄨ4') if c in '一不' else r != (char2phn[c] or [r])[0]):
                out += f'[:{r}]'
    return out


def sentence_readings(hanzi, roman):
    """A sentence's readings from its pinyin, or None if they don't line up with its characters, and
    the same with None where the pinyin word is a single character: the build read those out of
    context (地 dì, 得 de), so they are checked against but not imposed."""
    readings, sure = [], []
    for word in re.sub(r"[^\w' ]", ' ', roman).split():
        try:
            syllables = [tag(s) for s in zhuyin(word).split()]
        except ValueError:
            return None, None
        readings += syllables
        sure += syllables if len(syllables) > 1 else [None]
    return (readings, sure) if len(readings) == len(HAN.findall(hanzi)) else (None, None)


def load_sentences():
    """(sentence, text for the model, readings or None), in the order of their ids."""
    db = sqlite3.connect(f'file:{DICT}?mode=ro&immutable=1', uri=True)
    items = []
    for hanzi, roman in db.execute("SELECT hanzi, roman FROM sentences WHERE id IN "
                                   "(SELECT sid FROM examples WHERE lang = 'man') ORDER BY id"):
        readings, sure = sentence_readings(hanzi, roman)
        spoken = re.sub('[「」『』“”]', '', hanzi)
        items.append((hanzi, tagged(spoken, sure) if readings else spoken, readings))
    return items


def self_check(items):
    assert [tag(s) for s in 'ㄏㄠˇ ˙ㄉㄜ ㄧ ㄕˋ ㄦˊ ㄦ ˙ㄗ ㄧㄚˊi'.split()] == \
        ['ㄏㄠ3', 'ㄉㄜ5', 'ㄧ1', 'ㄕ4', 'ㄦ2', 'ㄦ5', 'ㄗ5', 'ㄧㄞ2']
    for hanzi, roman, spoken in [
            ('垃圾', 'lèsè', '垃[:ㄌㄜ4]圾[:ㄙㄜ4]'), ('星期一', 'xīngqí yī', '星期[:ㄑㄧ2]一'),
            ('銀行', 'yínháng', '銀行[:ㄏㄤ2]'), ('一百', 'yìbǎi', '一[:ㄧ4]百'), ('一樣', 'yīyàng', '一樣'),
            ('不是', 'bú shì', '不是'), ('不錯', 'bùcuò', '不錯'), ('慢慢地走', 'mànmàn dì zǒu', '慢慢地走')]:
        assert tagged(hanzi, sentence_readings(hanzi, roman)[1]) == spoken, hanzi
    known = {r for rs in char2phn.values() for r in rs}
    odd = {r for *_, rs in items for r in rs or [] if r not in known}
    unaligned = [i[0] for i in items if i[2] is None]
    print(f"{len(items)} sentences, {sum(len(HAN.findall(i[0])) for i in items)} characters, "
          f"{sum(i[1].count('[:') for i in items)} tagged; without aligned readings: {unaligned or 'none'}")
    print(f'readings the model has no example of: {sorted(odd) or "none"}')


class Voice:
    """BreezyVoice, conditioned once on the reference voice."""

    def __init__(self):
        import numpy as np
        import onnxruntime
        import torch
        import torchaudio
        import torchaudio.compliance.kaldi as kaldi
        import whisper
        from hyperpyyaml import load_hyperpyyaml

        self.torch, model = torch, f'{WEIGHTS}/breezy'
        with open(f'{model}/cosyvoice.yaml') as f:
            configs = load_hyperpyyaml(f)
        self.encode = configs['get_tokenizer']().encode
        for name in ('llm', 'flow', 'hift'):
            net = configs[name]
            net.load_state_dict(torch.load(f'{model}/{name}.pt', map_location='cpu', weights_only=True))
            setattr(self, name, net.cuda().eval())

        wav, rate = torchaudio.load(f'{OUT}/reference.wav')
        wav16 = torchaudio.functional.resample(wav, rate, 16000)

        def onnx(name, *inputs):
            session = onnxruntime.InferenceSession(f'{model}/{name}', providers=['CPUExecutionProvider'])
            return session.run(None, dict(zip((i.name for i in session.get_inputs()), inputs)))[0].flatten()

        mel = whisper.log_mel_spectrogram(wav16, n_mels=128)
        tokens = onnx('speech_tokenizer_v1.onnx', mel.numpy(), np.array([mel.shape[2]], dtype=np.int32))
        fbank = kaldi.fbank(wav16, num_mel_bins=80, dither=0, sample_frequency=16000)
        fbank = fbank - fbank.mean(dim=0, keepdim=True)
        self.speaker = torch.tensor(onnx('campplus.onnx', fbank[None].numpy()))[None].cuda()
        self.prompt = torch.tensor(tokens)[None].int().cuda()
        self.feat = configs['feat_extractor'](torchaudio.functional.resample(wav16, 16000, RATE)).transpose(1, 2).cuda()
        self.prompt_text = self.ids(REF_TEXT)

    def ids(self, text):
        return self.torch.tensor([self.encode(text, allowed_special='all')], dtype=self.torch.int32).cuda()

    def say(self, spoken, seed):
        torch = self.torch
        torch.manual_seed(seed)

        def length(t):
            return torch.tensor([t.shape[1]], dtype=torch.int32).cuda()

        text = self.ids(spoken)
        # Speech tokens (50 a second) bounded per character, not per text token: tags don't take time.
        chars = len(HAN.findall(spoken)) / text.shape[1]
        with torch.inference_mode():
            speech = self.llm.inference(
                text=text, text_len=length(text),
                prompt_text=self.prompt_text, prompt_text_len=length(self.prompt_text),
                prompt_speech_token=self.prompt, prompt_speech_token_len=length(self.prompt), embedding=self.speaker,
                beam_size=1, sampling=25, max_token_text_ratio=30 * chars + 50 / text.shape[1],
                min_token_text_ratio=5 * chars)
            mel = self.flow.inference(token=speech, token_len=length(speech), prompt_token=self.prompt,
                                      prompt_token_len=length(self.prompt), prompt_feat=self.feat,
                                      prompt_feat_len=length(self.feat), embedding=self.speaker)
            return self.hift.inference(mel=mel).cpu().numpy().flatten()


def levels(wav, rate=RATE):
    """RMS in dB of 10 ms frames."""
    import numpy as np
    n = rate // 100
    frames = wav[:len(wav) // n * n].reshape(-1, n)
    return 10 * np.log10((frames ** 2).mean(axis=1) + 1e-10)


def finish(wav):
    """Trims the silence around the speech (60 ms kept before, 120 after), and brings the speech
    (frames within 20 dB of the loudest) to -20 dBFS RMS, peaks at most -1.5 dBFS."""
    import numpy as np
    db = levels(wav)
    loud = np.flatnonzero(db > db.max() - 38)
    n = RATE // 100
    wav = wav[max(0, loud[0] - 6) * n:(loud[-1] + 13) * n].copy()
    fade = np.linspace(0, 1, n)
    wav[:n] *= fade
    wav[-n:] *= fade[::-1]
    db = levels(wav)
    speech = 10 * np.log10((10 ** (db[db > db.max() - 20] / 10)).mean())
    return wav * min(10 ** ((-20 - speech) / 20), 10 ** (-1.5 / 20) / np.abs(wav).max())


def to_ogg(wav):
    return subprocess.run(
        ['ffmpeg', '-v', 'error', '-f', 'f32le', '-ar', str(RATE), '-ac', '1', '-i', '-', '-ar', '24000',
         '-c:a', 'libopus', '-b:a', '24k', '-application', 'voip', '-map_metadata', '-1', '-f', 'ogg', '-'],
        input=wav.astype('float32').tobytes(), capture_output=True, check=True).stdout


def from_ogg(ogg, rate=16000):
    import numpy as np
    pcm = subprocess.run(['ffmpeg', '-v', 'error', '-i', '-', '-f', 'f32le', '-ar', str(rate), '-ac', '1', '-'],
                         input=ogg, capture_output=True, check=True).stdout
    return np.frombuffer(pcm, dtype='float32')


class Ear:
    """Checks a clip with a speech recogniser. Characters are compared by syllable without tone, any
    reading of the heard character counting: this finds missing, added or garbled words, not wrong
    tones, nor a polyphone read the other way when the recogniser still writes the same character."""

    def __init__(self):
        import sherpa_onnx
        from opencc import OpenCC
        self.asr = sherpa_onnx.OfflineRecognizer.from_sense_voice(
            f'{WEIGHTS}/asr/sense.onnx', f'{WEIGHTS}/asr/sense-tokens.txt', num_threads=4, language='zh')
        self.traditional = OpenCC('s2t').convert

    def hears(self, wav, rate=16000):
        stream = self.asr.create_stream()
        stream.accept_waveform(rate, wav)
        self.asr.decode_stream(stream)
        return self.traditional(stream.result.text)

    def problems(self, ogg, text, readings):
        import numpy as np
        wav = from_ogg(ogg)
        heard, n = HAN.findall(self.hears(wav)), len(HAN.findall(text))
        expected = [{r[:-1]} for r in readings] if readings else [syllables(c) for c in HAN.findall(text)]
        out = []
        if len(heard) != n or any(not e & syllables(c) for e, c in zip(expected, heard)):
            out.append('words')
        seconds, db = len(wav) / 16000 - .18, levels(wav, 16000)
        if not max(.15, .09 * n) < seconds < .6 + .45 * n:
            out.append('duration')
        if '0' * 61 in ''.join('1' if x > db.max() - 38 else '0' for x in db):  # over 0.6 s of silence
            out.append('silence')
        if (np.abs(wav) > .99).any():
            out.append('clipping')
        return out, ''.join(heard), round(seconds, 2)


def syllables(c):
    return {r[:-1] for r in char2phn[c]}


def make_reference(ear):
    """Slow, since BreezyVoice copies the pace too, and until the recogniser hears every word: this
    voice varies from one reading to the next."""
    import numpy as np
    import sherpa_onnx
    import soundfile
    d = f'{WEIGHTS}/ref'
    vits = sherpa_onnx.OfflineTtsVitsModelConfig(model=f'{d}/vits-mr-20250709.onnx', lexicon=f'{d}/lexicon.txt',
                                                 tokens=f'{d}/tokens.txt')
    tts = sherpa_onnx.OfflineTts(sherpa_onnx.OfflineTtsConfig(model=sherpa_onnx.OfflineTtsModelConfig(vits=vits)))
    for _ in range(20):
        audio = tts.generate(REF_TEXT, speed=.75)
        wav = np.array(audio.samples, dtype='float32')
        wav *= .7 / np.abs(wav).max()
        if HAN.findall(ear.hears(wav, audio.sample_rate)) == HAN.findall(REF_TEXT):
            soundfile.write(f'{OUT}/reference.wav', wav, audio.sample_rate)
            return
    sys.exit('no clear reading of the reference text')


def main():
    parser = argparse.ArgumentParser(description='Builds the Taiwan Mandarin voice (see the docstring).')
    parser.add_argument('--self-check', action='store_true', help='check the readings, generate nothing')
    parser.add_argument('--pilot', action='store_true', help='a sample spread over the deck')
    parser.add_argument('--limit', type=int, help='generate at most this many clips')
    parser.add_argument('--part', default='1/1', help='K/N: only this share, each with its own out/ to merge after')
    args = parser.parse_args()

    items = load_sentences()
    self_check(items)
    if args.self_check:
        return
    if args.pilot:
        items = items[::len(items) // PILOT_SENTENCES][:PILOT_SENTENCES]

    part, parts = map(int, args.part.split('/'))
    items = items[part - 1::parts]

    os.makedirs(OUT, exist_ok=True)
    ear = Ear()
    if not os.path.exists(f'{OUT}/reference.wav'):
        make_reference(ear)
    db = sqlite3.connect(f'{OUT}/sentences.db')
    db.execute('CREATE TABLE IF NOT EXISTS clips(key TEXT PRIMARY KEY, ogg BLOB)')
    db.execute('CREATE TABLE IF NOT EXISTS meta(key TEXT PRIMARY KEY, value TEXT)')
    db.executemany('INSERT OR REPLACE INTO meta VALUES (?, ?)', META.items())
    db.commit()
    done = {key for key, in db.execute('SELECT key FROM clips')}
    log = f'{OUT}/log.jsonl'
    tried = defaultdict(int)  # attempts of earlier runs, whose seeds would give the same clips
    if os.path.exists(log):
        for line in open(log, encoding='utf-8'):
            tried[json.loads(line)['key']] += 1
    todo = [i for i in items if f'man:{i[0]}' not in done][:args.limit]
    print(f'{len(todo)} clips to make, {len(items) - len(todo)} done or beyond the limit')
    if not todo:
        return

    voice, start, missed, size = Voice(), time.time(), [], 0
    with open(log, 'a', encoding='utf-8') as log:
        for n, (text, spoken, readings) in enumerate(todo, 1):
            key = f'man:{text}'
            for attempt in range(tried[key], tried[key] + TRIES):
                ogg = to_ogg(finish(voice.say(spoken, zlib.crc32(f'{key}#{attempt}'.encode()))))
                problems, heard, seconds = ear.problems(ogg, text, readings)
                log.write(json.dumps({'key': key, 'spoken': spoken, 'attempt': attempt, 'seconds': seconds,
                                      'heard': heard, 'problems': problems}, ensure_ascii=False) + '\n')
                log.flush()
                if not problems:
                    db.execute('INSERT INTO clips VALUES (?, ?)', (key, ogg))
                    db.commit()
                    size += len(ogg)
                    break
            else:
                missed.append(text)
            if n % 50 == 0 or n == len(todo):
                spent = time.time() - start
                print(f'{n}/{len(todo)}, {spent / n:.2f} s a clip, {size / 1e6:.2f} MB, {len(missed)} missed, '
                      f'{spent / n * (len(todo) - n) / 3600:.1f} h left', flush=True)
    print(f'missed: {" ".join(missed) or "none"}')


if __name__ == '__main__':
    main()
