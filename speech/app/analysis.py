# SPDX-License-Identifier: LicenseRef-Akroa
"""CPU analysis with sherpa-onnx: where speech is, where music is, and who speaks when.

Models (all loaded from local files, see README for licences):
  silero VAD, a zipformer AudioSet tagger, a 3D-Speaker embedding model, and
  one of two speaker splitters: NVIDIA Nemotron 3 Diarization when this
  install can run it, pyannote segmentation 3.0 (ONNX) otherwise.
Splitting returns turn times and anonymous speaker numbers only. A voice
vector is made in one place, `voices`, for the speakers and stretches a
request names, and is returned to that request. None is kept here.
"""
from __future__ import annotations

import math
import os
import threading

import numpy as np
import sherpa_onnx

from . import voiceprint
from .audio import SAMPLE_RATE
from .turns import Interval, Turn, activity_to_turns, frames_to_intervals, normalize

SPEECH_LABELS = ("Speech", "Male speech, man speaking", "Female speech, woman speaking",
                 "Child speech, kid speaking", "Conversation", "Narration, monologue")
MUSIC_LABELS = ("Music",)

EMBEDDER = "3dspeaker_speech_eres2net_sv_en_voxceleb_16k.onnx"
NEMOTRON = ("sherpa-onnx-nemotron-3-diarization-fp32-2026-12-21", "nemotron-3-diarization.onnx")
# The whole-recording profile: the model sees 27.2 s at a time plus 3.2 s of
# what follows. The live profiles trade accuracy for a delay nobody waits on here.
NEMOTRON_CHUNK_MS = 27200


def pick_splitter(models_dir: str, want: str = "auto") -> str:
    """"nemotron" when the installed sherpa-onnx has it and its model file is
    there, "pyannote" otherwise. Asking for nemotron by name where it cannot
    run is an error, so a wrong install is seen at once."""
    able = hasattr(sherpa_onnx, "OnlineSpeakerDiarization") and os.path.isfile(os.path.join(models_dir, *NEMOTRON))
    if want == "pyannote":
        return "pyannote"
    if want == "nemotron" and not able:
        raise RuntimeError("SPEAKER_SPLITTER=nemotron needs a sherpa-onnx with OnlineSpeakerDiarization "
                           "and the model from scripts/fetch_models.sh")
    return "nemotron" if able else "pyannote"


class Analyzer:
    def __init__(self, models_dir: str, threads: int = 4, vad_threshold: float = 0.5,
                 music_threshold: float = 0.5, speech_threshold: float = 0.3,
                 music_min_seconds: float = 2.0, cluster_threshold: float = 0.5, splitter: str = "auto"):
        self.dir = models_dir
        self.threads = threads
        self.vad_threshold = vad_threshold
        self.music_threshold = music_threshold
        self.speech_threshold = speech_threshold
        self.music_min_seconds = music_min_seconds
        self.cluster_threshold = cluster_threshold
        self.splitter = pick_splitter(models_dir, splitter)
        self._lock = threading.Lock()
        self._tagger = None
        self._sd = None
        self._nemotron = None
        self._embedder = None
        self._cohort = None

    def _path(self, *parts: str) -> str:
        p = os.path.join(self.dir, *parts)
        if not os.path.isfile(p):
            raise FileNotFoundError(f"model file missing: {p} (run scripts/fetch_models.sh)")
        return p

    # ---- speech -----------------------------------------------------------
    def speech_intervals(self, samples: np.ndarray) -> list[Interval]:
        cfg = sherpa_onnx.VadModelConfig()
        cfg.silero_vad.model = self._path("silero_vad_v5.onnx")
        cfg.silero_vad.threshold = self.vad_threshold
        cfg.silero_vad.min_silence_duration = 0.25
        cfg.silero_vad.min_speech_duration = 0.1
        cfg.silero_vad.max_speech_duration = 60.0
        cfg.sample_rate = SAMPLE_RATE
        cfg.num_threads = 1
        vad = sherpa_onnx.VoiceActivityDetector(cfg, buffer_size_in_seconds=180)
        out: list[Interval] = []

        def drain():
            while not vad.empty():
                seg = vad.front
                out.append((seg.start / SAMPLE_RATE, (seg.start + len(seg.samples)) / SAMPLE_RATE))
                vad.pop()

        # Feed one model window at a time. Larger blocks make the detector lose
        # speech that ended before the block did (seen with sherpa-onnx 2.0.4).
        step = cfg.silero_vad.window_size
        for i in range(0, len(samples), step):
            vad.accept_waveform(samples[i:i + step])
            drain()
        vad.flush()
        drain()
        return normalize(out)

    # ---- music ------------------------------------------------------------
    def _get_tagger(self):
        if self._tagger is None:
            d = "sherpa-onnx-zipformer-small-audio-tagging-2024-04-15"
            cfg = sherpa_onnx.AudioTaggingConfig(
                model=sherpa_onnx.AudioTaggingModelConfig(
                    zipformer=sherpa_onnx.OfflineZipformerAudioTaggingModelConfig(
                        model=self._path(d, "model.int8.onnx")),
                    num_threads=self.threads, provider="cpu"),
                labels=self._path(d, "class_labels_indices.csv"), top_k=527)
            self._tagger = sherpa_onnx.AudioTagging(cfg)
        return self._tagger

    def music_scores(self, samples: np.ndarray, hop: float = 1.0, context: float = 1.0):
        """Per one-second frame: (music probability, speech probability), each scored
        on the frame plus one second of context either side."""
        tagger = self._get_tagger()
        n = len(samples)
        frames = max(1, math.ceil(n / SAMPLE_RATE / hop))
        out = []
        for i in range(frames):
            a = max(0, int((i * hop - context) * SAMPLE_RATE))
            b = min(n, int(((i + 1) * hop + context) * SAMPLE_RATE))
            if b - a < SAMPLE_RATE:                      # very short file: use all of it
                a, b = 0, n
            s = tagger.create_stream()
            s.accept_waveform(SAMPLE_RATE, samples[a:b])
            probs = {e.name: e.prob for e in tagger.compute(s, top_k=527)}
            out.append((max(probs.get(k, 0.0) for k in MUSIC_LABELS),
                        max(probs.get(k, 0.0) for k in SPEECH_LABELS)))
        return out

    def music_intervals(self, samples: np.ndarray) -> list[Interval]:
        """Stretches that are music without speech."""
        with self._lock:
            scores = self.music_scores(samples)
        flags = [m >= self.music_threshold and s < self.speech_threshold for m, s in scores]
        return frames_to_intervals(flags, 1.0, len(samples) / SAMPLE_RATE, self.music_min_seconds)

    # ---- speakers ---------------------------------------------------------
    def _sd_config(self, num_clusters: int):
        return sherpa_onnx.OfflineSpeakerDiarizationConfig(
            segmentation=sherpa_onnx.OfflineSpeakerSegmentationModelConfig(
                pyannote=sherpa_onnx.OfflineSpeakerSegmentationPyannoteModelConfig(
                    model=self._path("sherpa-onnx-pyannote-segmentation-3-0", "model.onnx")),
                num_threads=self.threads),
            embedding=sherpa_onnx.SpeakerEmbeddingExtractorConfig(
                model=self._path(EMBEDDER),
                num_threads=self.threads),
            clustering=sherpa_onnx.FastClusteringConfig(
                num_clusters=num_clusters, threshold=self.cluster_threshold),
            min_duration_on=0.3, min_duration_off=0.5)

    def _run_sd(self, samples: np.ndarray, num_clusters: int) -> list[Turn]:
        cfg = self._sd_config(num_clusters)
        if self._sd is None:
            self._sd = sherpa_onnx.OfflineSpeakerDiarization(cfg)
        else:
            self._sd.set_config(cfg)
        result = self._sd.process(samples).sort_by_start_time()
        return [Turn(str(r.speaker), float(r.start), float(r.end)) for r in result]

    def _run_nemotron(self, samples: np.ndarray) -> list[Turn]:
        if self._nemotron is None:
            self._nemotron = sherpa_onnx.OnlineSpeakerDiarization(sherpa_onnx.OnlineSpeakerDiarizationConfig(
                model=self._path(*NEMOTRON), chunk_size_ms=NEMOTRON_CHUNK_MS, num_threads=self.threads))
        sd = self._nemotron
        stream = sd.create_stream()
        activity: list[int] = []
        hop = 0.0

        def drain():
            nonlocal hop
            while sd.is_ready(stream):
                sd.decode_stream(stream)
                block = sd.get_result(stream)
                hop = float(block.frame_shift) or hop
                bits = [int(b) for b in block.speaker_activity]
                start = int(block.start_frame)
                # A later block may give a better answer for frames already seen.
                if len(activity) < start + len(bits):
                    activity.extend([0] * (start + len(bits) - len(activity)))
                activity[start:start + len(bits)] = bits

        for i in range(0, len(samples), SAMPLE_RATE):
            stream.accept_waveform(SAMPLE_RATE, samples[i:i + SAMPLE_RATE])
            drain()
        stream.input_finished()
        drain()
        return activity_to_turns(activity, hop) if hop else []

    def diarize(self, samples: np.ndarray, min_speakers: int | None = None,
                max_speakers: int | None = None) -> list[Turn]:
        """Speaker turns. Nemotron finds up to eight speakers by itself and
        takes no count. With the other splitter the speaker count is found by
        clustering unless the caller fixes it, or the result falls outside
        min/max, in which case the nearest bound is used."""
        with self._lock:
            if self.splitter == "nemotron":
                return self._run_nemotron(samples)
            if min_speakers and max_speakers and min_speakers == max_speakers:
                return self._run_sd(samples, min_speakers)
            turns = self._run_sd(samples, -1)
            count = len({t.speaker for t in turns})
            if max_speakers and count > max_speakers:
                turns = self._run_sd(samples, max_speakers)
            elif min_speakers and count < min_speakers and turns:
                turns = self._run_sd(samples, min_speakers)
            return turns

    # ---- voices -----------------------------------------------------------
    def _embed(self, samples: np.ndarray) -> np.ndarray:
        if self._embedder is None:
            self._embedder = sherpa_onnx.SpeakerEmbeddingExtractor(sherpa_onnx.SpeakerEmbeddingExtractorConfig(
                model=self._path(EMBEDDER), num_threads=self.threads))
        stream = self._embedder.create_stream()
        stream.accept_waveform(SAMPLE_RATE, samples)
        stream.input_finished()
        return voiceprint.unit(np.asarray(self._embedder.compute(stream), np.float32))

    def voices(self, samples: np.ndarray, speakers: dict[str, list[Interval]], track: str) -> dict[str, dict]:
        """One voice vector per named speaker, from the stretches the caller
        gives for them. A speaker with too little sound is left out. Nothing
        is kept: the vectors exist in the answer only."""
        with self._lock:
            if self._cohort is None:
                self._cohort = voiceprint.load_cohort()
            out = {}
            for label, ranges in speakers.items():
                cut = voiceprint.pieces(ranges, len(samples) / SAMPLE_RATE)
                embed = lambda a, b: self._embed(samples[int(a * SAMPLE_RATE):int(b * SAMPLE_RATE)])
                parts, lengths = [embed(a, b) for a, b in cut], [b - a for a, b in cut]
                if not parts:
                    continue
                vector = voiceprint.unit(sum(v * s for v, s in zip(parts, lengths)))
                mean, std = voiceprint.cohort_stats(vector, self._cohort[track])
                short = voiceprint.short_pieces(cut)
                alike = voiceprint.halves_alike([embed(a, b) for a, b in short], [b - a for a, b in short],
                                                self._cohort[track])
                out[label] = {"vector": [round(float(x), 6) for x in vector], "seconds": round(sum(lengths), 2),
                              "mean": round(mean, 6), "std": round(std, 6),
                              "alike": None if alike is None else round(alike, 3)}
            return out
