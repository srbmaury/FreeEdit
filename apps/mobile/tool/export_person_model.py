"""Pack the web app's person model for android/app/src/main/cpp/person.cpp.

Run from the repository root with the web app's background environment, after
the web app has fetched the model once:
    .venv-background/bin/python apps/mobile/tool/export_person_model.py

The file holds "PERSON01", the number of steps, of buffers and of weights, eleven
numbers for each step, and the weights as little-endian 16-bit floats. Convolution
weights are stored [kernel place][input][output].
"""
import hashlib
from pathlib import Path

import numpy as np
from mediapipe.tasks.metadata import schema_py_generated as schema

SOURCE = Path.home() / ".cache/freeedit/selfie_segmenter_v1.tflite"
SHA256 = "191ac9529ae506ee0beefa6b2c945a172dab9d07d1e802a290a4e4038226658b"
OUT = Path(__file__).parent.parent / "android/app/src/main/assets/person.bin"
CONV, DEPTHWISE, UP, RELU, HARD_SWISH, SIGMOID, AVERAGE, ADD, SCALE, DOUBLE = range(10)
SIMPLE = {"RELU": RELU, "HARD_SWISH": HARD_SWISH, "LOGISTIC": SIGMOID, "ADD": ADD, "MUL": SCALE}

data = SOURCE.read_bytes()
assert hashlib.sha256(data).hexdigest() == SHA256
model = schema.Model.GetRootAsModel(data, 0)
graph = model.Subgraphs(0)
names = {v: k for k, v in vars(schema.BuiltinOperator).items() if isinstance(v, int)}
constants, weights, steps = {}, [], []


def shape(i):
    return graph.Tensors(i).ShapeAsNumpy().tolist()


def put(values):
    at = sum(w.size for w in weights)
    weights.append(values.astype("<f2").ravel())
    return at


def options(op, kind):
    table = op.BuiltinOptions()
    result = kind()
    result.Init(table.Bytes, table.Pos)
    return result


for k in range(graph.OperatorsLength()):
    op = graph.Operators(k)
    code = model.OperatorCodes(op.OpcodeIndex())
    name = names[max(code.BuiltinCode(), code.DeprecatedBuiltinCode())]
    ins, out = op.InputsAsNumpy().tolist(), op.OutputsAsNumpy().tolist()[0]
    if name == "DEQUANTIZE":
        raw = model.Buffers(graph.Tensors(ins[0]).Buffer()).DataAsNumpy()
        constants[out] = raw.tobytes()
        continue
    _, h, w, c = shape(out)
    kernel, stride, weight, bias = 1, 1, -1, -1
    second = -1

    def constant(i):
        # Half floats, or full ones where the converter kept them.
        raw = constants.get(i)
        if raw is not None:
            return np.frombuffer(raw, "<f2").reshape(shape(i))
        raw = model.Buffers(graph.Tensors(i).Buffer()).DataAsNumpy().tobytes()
        kind = "<f4" if graph.Tensors(i).Type() == 0 else "<f2"
        return np.frombuffer(raw, kind).reshape(shape(i))

    if name in ("CONV_2D", "DEPTHWISE_CONV_2D"):
        o = options(op, schema.Conv2DOptions if name == "CONV_2D" else schema.DepthwiseConv2DOptions)
        assert o.FusedActivationFunction() == 0 and o.StrideH() == o.StrideW()
        values = constant(ins[1])
        kernel, stride = values.shape[1], o.StrideH()
        assert kernel == values.shape[2] and (o.Padding() == 0 or kernel == 1)
        if name == "CONV_2D":
            kind, values = CONV, values.transpose(1, 2, 3, 0)
        else:
            assert o.DepthMultiplier() == 1
            kind = DEPTHWISE
        weight, bias = put(values), put(constant(ins[2]))
    elif name == "CUSTOM":
        assert code.CustomCode() == b"Convolution2DTransposeBias" and k == graph.OperatorsLength() - 2
        values = constant(ins[1])
        assert values.shape == (1, 2, 2, 16)
        kind, kernel, stride = UP, 2, 2
        weight, bias = put(values.transpose(1, 2, 3, 0)), put(constant(ins[2]))
    elif name == "AVERAGE_POOL_2D":
        o = options(op, schema.Pool2DOptions)
        assert [o.FilterHeight(), o.FilterWidth()] == shape(ins[0])[1:3]
        kind = AVERAGE
    elif name == "RESIZE_BILINEAR":
        o = options(op, schema.ResizeBilinearOptions)
        assert o.HalfPixelCenters() and not o.AlignCorners() and h == 2 * shape(ins[0])[1]
        kind = DOUBLE
    else:
        kind = SIMPLE[name]
        if name in ("ADD", "MUL"):
            second = ins[1]
            if name == "MUL":
                assert shape(second)[1:3] == [1, 1]
            else:
                assert shape(second) == shape(ins[0])
    steps.append([kind, ins[0], second, out, h, w, c, kernel, stride, weight, bias])

# Buffers are used again once nothing needs what they hold. 0 is the picture.
last = {}
for n, s in enumerate(steps):
    for i in s[1:3]:
        last[i] = n
place, free, count = {0: 0}, [], 1
for n, s in enumerate(steps):
    if free:
        place[s[3]] = free.pop()
    else:
        place[s[3]] = count
        count += 1
    reads = {i for i in s[1:3] if i > 0}
    s[1:4] = [place[i] if i >= 0 else -1 for i in s[1:4]]
    free += [place[i] for i in reads if last[i] == n]

packed = np.concatenate(weights)
OUT.write_bytes(
    b"PERSON01"
    + np.array([len(steps), count, packed.size], "<i4").tobytes()
    + np.array(steps, "<i4").tobytes()
    + packed.tobytes()
)
print(len(steps), "steps,", count, "buffers,", OUT.stat().st_size, "bytes")
