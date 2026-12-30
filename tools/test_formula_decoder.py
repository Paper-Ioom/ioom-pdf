"""Regression tests for safe decoder pruning and reuse of image-only attention."""
from hashlib import sha256
import json
from pathlib import Path
import platform
from types import SimpleNamespace
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import Mock, patch

import numpy as np

from formula_ocr import ImageRecognizer, SCAN_COST_LIMIT
from prepare_formula_decoder import _split


class DecoderTests(unittest.TestCase):
    crop = np.zeros((1, 1, 32, 64))

    def recognizer(self):
        model = ImageRecognizer(None, 1)
        model.encoder = Mock()
        model.encoder.run.return_value = [self.crop]
        model.decoder = Mock()
        model.tokenizer = Mock()
        model.tokenizer.decode.return_value = "x=y"
        return model

    def test_rejects_only_when_best_possible_average_is_too_costly(self):
        model = self.recognizer()
        uncertain = [np.array([[[0., 1., 0.]]])]
        model.decoder.run.return_value = uncertain
        self.assertEqual(model._decode(self.crop, score=True), (None, float("inf")))
        # 72 tokens allowed. Each token costs log(1 + 2/e).
        self.assertEqual(model.decoder.run.call_count, 10)
        end = [np.array([[[0., 0., 25.]]])]
        confident = [np.array([[[0., 25., 0.]]])]
        model.decoder.run.side_effect = [uncertain] + [confident] * 6 + [end]
        result, cost = model._decode(self.crop, score=True)
        self.assertEqual(result, "x=y")
        self.assertLess(cost, SCAN_COST_LIMIT)
        self.assertGreater(cost, 0)

    def test_unscored_model_does_not_prune_by_loss(self):
        model = self.recognizer()
        model.decoder.run.side_effect = [[np.array([[[0., 1., 0.]]])]] * 12 + [[np.array([[[0., 0., 1.]]])]]
        self.assertEqual(model._decode(self.crop), ("x=y", 0.))

    def test_new_projection_per_crop_and_full_prefix_per_token(self):
        model = self.recognizer()
        images = [np.full((1, 3, 256), i) for i in (3, 7)]
        model.encoder.run.side_effect = [[image] for image in images]
        project = Mock()
        project.get_outputs.return_value = [SimpleNamespace(name="key"), SimpleNamespace(name="value")]
        project.run.side_effect = lambda _, feed: [feed["context"], feed["context"] + 1]
        steps = []

        def token(_, feed):
            self.assertEqual(set(feed), {"x", "mask", "key", "value"})
            self.assertEqual(feed["x"].shape, feed["mask"].shape)
            self.assertTrue(feed["mask"].all())
            steps.append((feed["key"].item(0), feed["value"].item(0), feed["x"][0].tolist()))
            return [np.array([[[0., 0., 20.] if feed["x"].size == 2 else [0., 20., 0.]]])]

        model.decoder.run.side_effect = token
        model.split_decoder = (project, model.decoder)
        for _ in images:
            self.assertEqual(model._decode(self.crop)[0], "x=y")
        self.assertEqual(project.run.call_count, 2)
        self.assertEqual(steps, [(3, 4, [1]), (3, 4, [1, 1]), (7, 8, [1]), (7, 8, [1, 1])])

    def test_unrecognized_source_is_never_specialized(self):
        with self.assertRaises(ValueError):
            _split(b"another model")

    def test_old_missing_and_stale_cache_use_original_decoder(self):
        with TemporaryDirectory() as temp:
            models = Path(temp)
            manifest = models / "decoder-v1.json"
            files = ("decoder.onnx", "decoder_image.onnx", "decoder_step.onnx")
            for name in files:
                (models / name).write_bytes(name.encode())
            digests = {name: sha256(name.encode()).hexdigest() for name in files}

            digests.update(runtime="test", machine=platform.machine())

            def worker():
                model = ImageRecognizer(models, 2)
                model.runtime = (SimpleNamespace(__version__="test"), None)
                model.session = Mock(side_effect=lambda name: name)
                return model

            def fallback():
                model = worker()
                self.assertIsNone(model.split_decoder)
                self.assertEqual(model.decoder, "decoder")
                model.session.assert_called_once_with("decoder")

            fallback()
            manifest.write_text(json.dumps(dict(digests, runtime="old")))
            fallback()
            manifest.write_text(json.dumps(digests))
            self.assertEqual(worker().split_decoder, ("decoder_image", "decoder_step"))
            for name in files:
                (models / name).write_bytes(b"other")
                fallback()
                (models / name).write_bytes(name.encode())
            (models / files[1]).unlink()
            with patch("sys.stderr") as errors:
                fallback()
                errors.write.assert_called()
