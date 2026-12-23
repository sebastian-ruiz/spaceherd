# Third-party code

Spaceherd for Linux is built from [Ghostty](https://github.com/ghostty-org/ghostty), with changes:

```
MIT License

Copyright (c) 2024 Mitchell Hashimoto, Ghostty contributors

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

The `.deb` also has these libraries next to the app, unchanged. Their licences are in the `licenses` folder beside this
file, and [`libs.sh`](https://github.com/sebastian-ruiz/spaceherd/blob/native/linux/libs.sh) says where their source
comes from and how they were built. You can put your own builds of them in the app's `lib` folder.

| Library | Licence |
|---|---|
| GTK 4.18, libadwaita 1.7 | LGPL 2.1 or later |
| Pango 1.56 | LGPL 2.0 or later |
| cairo 1.18 | LGPL 2.1 or MPL 1.1 |
| HarfBuzz 13, libwayland 1.24, gtk4-layer-shell | MIT |
| libjpeg-turbo 2.1 (Ubuntu's build) | IJG, BSD and zlib |
