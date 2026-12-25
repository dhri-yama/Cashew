"""Writes assets/shop-model/shop-model.bin: scale and biases as float32, then one
int8 per bucket and label, bucket by bucket. Also writes the test's expected answers."""
import json, sys, numpy as np
from model import *
from hand import H

m = np.load('m.npz'); W, b = m['W'], m['b']
s = np.float32(np.abs(W).max() / 127); q = np.round(W / s).astype(np.int8)
open(sys.argv[1], 'wb').write(np.array([s, *b], '<f4').tobytes() + q.tobytes())
names = [x for v in H.values() for x in v] + ["Domino's 24x7", 'paytmqr2810', 'q123456789', 'bharatpe', 'srikrishnatiffins', 'suresh1990', 'gpay', 'vyapar', 'balajimedicals', 'mab', '9876543210']
p = pred([norm(n) for n in names], q * s, b, BITS)
json.dump([[n, L[r.argmax()], round(float(r.max()), 4)] for n, r in zip(names, p)], open(sys.argv[2], 'w'), indent=0)
