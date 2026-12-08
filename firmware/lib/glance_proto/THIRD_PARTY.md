# Third-party notices

## stb_image (integer IDCT)

`src/glance_jpeg.c` (and its Swift twin, `app/Sources/GlanceCore/Graphics/JPEG.swift`)
adapts the integer inverse DCT of `stb_image.h` (`stbi__idct_block`): the same
12-bit constants, rounding and clamping, rewritten in Glance's style. Nothing
else in the decoder comes from stb_image.

stb_image is offered under two licences, of which Glance takes the MIT one.
It is compatible with Glance's own MIT licence; the notice must stay with the
code:

```
MIT License
Copyright (c) 2017 Sean Barrett
Permission is hereby granted, free of charge, to any person obtaining a copy of
this software and associated documentation files (the "Software"), to deal in
the Software without restriction, including without limitation the rights to
use, copy, modify, merge, publish, distribute, sublicense, and/or sell copies
of the Software, and to permit persons to whom the Software is furnished to do
so, subject to the following conditions:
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

## The IJG "islow" algorithm

stb_image's IDCT is itself a re-implementation of the "islow" algorithm in
`jidctint.c` of the Independent JPEG Group's libjpeg (Loeffler, Ligtenberg and
Moschytz). No libjpeg code is included; in the spirit of the IJG's request:
this software is based in part on the work of the Independent JPEG Group.

## Tables

The quantisation and Huffman tables are the example tables of ITU-T T.81
Annex K, and the colour conversion follows JFIF 1.02; both are standards,
not code.
