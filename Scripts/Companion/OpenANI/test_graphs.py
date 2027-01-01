"""Architecture and tracing tests with no trained weights or shipped outputs."""
import argparse
from pathlib import Path
import sys
from upstream import prepare, CACHE


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cache", type=Path, default=CACHE)
    args = parser.parse_args()
    prepare(args.cache, offline=True, sources_only=True)
    sys.path.insert(1, str(args.cache.resolve()))
    import torch
    from openani import model, garment
    import graphs
    torch.set_num_threads(2)
    torch.manual_seed(1245)
    ae = model.MotionAutoencoder(width=384, layers=4, heads=6).eval()
    body = model.body_flow(width=384, layers=8, heads=6, styles=84, gestures=8, direct=True).eval()
    face = model.face_flow(width=256, layers=5, heads=4, styles=84, gestures=1).eval()
    # FlowModel zero-initializes these layers. Exercise attention and garment paths.
    for flow in (body, face):
        torch.nn.init.normal_(flow.head.weight, std=.025)
        torch.nn.init.normal_(flow.condition.garment.weight, std=.01)
    stats = dict(mean=torch.randn(370), std=.5+torch.rand(370), latent_std=.77, mel_mean=-4., mel_std=3.)
    fs = dict(face_mean=.1*torch.rand(52), face_std=.1+.1*torch.rand(52), mel_mean=-3., mel_std=2.)
    for name, module in graphs.modules(ae, body, face, stats, fs).items():
        traced, references = graphs.trace(name, module, torch.randn(1, 4, 370))
        assert len(references) == 4
        assert "multi_head_attention" not in str(traced.inlined_graph)
        assert "scaled_dot_product_attention" not in str(traced.inlined_graph)
        assert all(y.abs().sum() > 0 for _, y in references)
        # Independent wiring check against the producer equations, including
        # the face-specific normalization and raw garment conversion.
        with torch.no_grad():
            for inputs, target in references:
                if name == "MotionDecoder":
                    norm = (inputs["history"] - stats["mean"]) / stats["std"]
                    prediction = ae.decode(norm, inputs["latent"] * stats["latent_std"])
                    expected = prediction * stats["std"] + stats["mean"]
                else:
                    is_body = name == "BodyFlow"
                    values = stats if is_body else fs
                    prefix = "" if is_body else "face_"
                    norm = (inputs["history"] - values[prefix + "mean"]) / values[prefix + "std"]
                    audio = (inputs["mel"] - values["mel_mean"]) / values["mel_std"]
                    worn = garment.describe(inputs["garment"]) if is_body else None
                    net = body if is_body else face
                    expected = net(inputs["x"], inputs["t"], norm, audio, inputs["turn"],
                                   inputs["remaining"], inputs["style"], inputs["gesture"],
                                   inputs["cue"], inputs["anchor"], garment=worn, command=inputs.get("command"))
                torch.testing.assert_close(expected, target)
        print(name, "TorchScript matches original operations on 4 synthetic inputs (untrained)")


if __name__ == "__main__":
    main()
