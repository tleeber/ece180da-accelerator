"""Train the accelerator's network in float on MNIST (needs: pip install torch torchvision).
Run from the repo root:  python3 accel/tools/train_mnist.py
Network = conv5x5(1->3)+ReLU, maxpool2, conv5x5(3->3)+ReLU, maxpool2, fc(48->10). Input is pixel/255 with NO
mean/std normalisation, so the integer pipeline (pixels 0..255) is an exact rescaling. Saves accel/tools/mnist_float.npz.
"""
import numpy as np, torch, torch.nn as nn, torch.nn.functional as F
from torchvision import datasets

torch.manual_seed(0)
tr = datasets.MNIST("accel/tools/_mnist", train=True, download=True)
te = datasets.MNIST("accel/tools/_mnist", train=False, download=True)
xtr = tr.data.float().div(255).unsqueeze(1); ytr = tr.targets
xte = te.data.float().div(255).unsqueeze(1); yte = te.targets

class Net(nn.Module):
    def __init__(s):
        super().__init__()
        s.c1 = nn.Conv2d(1, 3, 5); s.c2 = nn.Conv2d(3, 3, 5); s.fc = nn.Linear(48, 10)
    def forward(s, x):
        x = F.max_pool2d(F.relu(s.c1(x)), 2)
        x = F.max_pool2d(F.relu(s.c2(x)), 2)
        return s.fc(x.flatten(1))          # flatten order is (c, y, x); the exporter permutes to (y, x, c)

net = Net(); opt = torch.optim.Adam(net.parameters(), 3e-3)
sched = torch.optim.lr_scheduler.StepLR(opt, 4, 0.3)
for ep in range(12):
    perm = torch.randperm(len(xtr))
    for i in range(0, len(xtr), 128):
        idx = perm[i:i + 128]
        opt.zero_grad(); F.cross_entropy(net(xtr[idx]), ytr[idx]).backward(); opt.step()
    sched.step()
    with torch.no_grad(): acc = (net(xte).argmax(1) == yte).float().mean().item()
    print(f"epoch {ep + 1:2d}  float test accuracy {acc * 100:.2f}%")

g = lambda t: t.detach().numpy()
np.savez("accel/tools/mnist_float.npz",
         w1=g(net.c1.weight), b1=g(net.c1.bias), w2=g(net.c2.weight), b2=g(net.c2.bias),
         wf=g(net.fc.weight), bf=g(net.fc.bias),
         test_x=te.data.numpy().astype(np.uint8), test_y=te.targets.numpy(),
         calib_x=tr.data[:3000].numpy().astype(np.uint8))
print("saved accel/tools/mnist_float.npz  -> next: python3 accel/tools/quantize_export.py")
