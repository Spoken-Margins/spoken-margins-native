"""The audio the models make when run from Python, to hold the Kotlin ports to (VoiceModelTest).

Usage: python make_reference.py <Kitten folder> <Supertonic folder>   (needs onnxruntime and numpy)
The ids in ids.json are the Swift front end's for SENTENCE. Supertonic starts from the same fixed "noise" as the test.
Writes reference.json: the loudness (RMS) of every 50 ms of each waveform, after the same trims the app makes.
"""
import json, math, sys
from pathlib import Path
import numpy as np
import onnxruntime as ort

here = Path(__file__).parent
ids = json.loads((here / "ids.json").read_text())
kitten, supertonic = Path(sys.argv[1]), Path(sys.argv[2])

def session(path):
    options = ort.SessionOptions()
    options.intra_op_num_threads = 2
    return ort.InferenceSession(str(path), options, providers=["CPUExecutionProvider"])

def trim(wave, rate):
    """SessionKit's SpeechSilenceTrim."""
    window = round(rate * 0.010)
    speech = [i for i in range(len(wave) // window)
              if np.sum(np.square(wave[i * window:(i + 1) * window], dtype=np.float64)) > 0.0001 * window]
    start = max(0, speech[0] * window - round(rate * 0.05))
    return wave[start:min(len(wave), (speech[-1] + 1) * window + round(rate * 0.12))]

def envelope(wave, rate):
    window = rate // 20
    return [round(float(np.sqrt(np.mean(np.square(wave[i:i + window], dtype=np.float64)))), 5)
            for i in range(0, len(wave) - window + 1, window)]

voice = np.fromfile(kitten / "voice.f32", dtype="<f4").reshape(400, 256)
wave = session(kitten / "kitten_tts_nano_v0_8.onnx").run(["waveform"], {
    "input_ids": np.array([ids["kitten"]], np.int64), "style": voice[[ids["kittenStyleRow"]]],
    "speed": np.array([0.8], np.float32)})[0].reshape(-1)[:-5000]
wave = trim(wave, 24000)
out = {"kitten": {"samples": len(wave), "envelope": envelope(wave, 24000)}}

onnx = supertonic / "onnx"
config = json.loads((onnx / "tts.json").read_text())
style = json.loads((supertonic / "voice_styles" / "M2.json").read_text())
def component(name):
    return np.array(style[name]["data"], np.float32).reshape(style[name]["dims"])
text = np.array([ids["supertonic"]], np.int64)
mask = np.ones((1, 1, text.shape[1]), np.float32)
duration = session(onnx / "duration_predictor.onnx").run(["duration"], {"text_ids": text, "style_dp": component("style_dp"), "text_mask": mask})[0]
embedding = session(onnx / "text_encoder.onnx").run(["text_emb"], {"text_ids": text, "style_ttl": component("style_ttl"), "text_mask": mask})[0]
rate = config["ae"]["sample_rate"]
samples = int(rate * float(duration.reshape(-1)[0]))
chunk = config["ae"]["base_chunk_size"] * config["ttl"]["chunk_compress_factor"]
length = (samples + chunk - 1) // chunk
dimension = config["ttl"]["latent_dim"] * config["ttl"]["chunk_compress_factor"]
latent = np.array([math.sin(i * 12.9898) for i in range(dimension * length)], np.float32).reshape(1, dimension, length)
estimator = session(onnx / "vector_estimator.onnx")
for step in range(8):
    latent = estimator.run(["denoised_latent"], {
        "noisy_latent": latent, "text_emb": embedding, "style_ttl": component("style_ttl"),
        "latent_mask": np.ones((1, 1, length), np.float32), "text_mask": mask,
        "current_step": np.array([step], np.float32), "total_step": np.array([8], np.float32)})[0]
wave = session(onnx / "vocoder.onnx").run(["wav_tts"], {"latent": latent})[0].reshape(-1)[:samples]
wave = trim(wave, rate)
out["supertonic"] = {"samples": len(wave), "envelope": envelope(wave, rate)}
(here / "reference.json").write_text(json.dumps(out, separators=(",", ":")) + "\n")
print({k: v["samples"] for k, v in out.items()})
