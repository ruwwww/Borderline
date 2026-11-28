# License and Attribution

## Procedural Street Graph Algorithm (`city_graph_generator.gd`, `priority_queue.gd`)

The street-network growth pipeline (`PriorityQueue`, `global_goals`, and `local_constraints`
with spatial-hash intersection, snapping, and segment splitting) is adapted from:

- **t-mw/citygen** (procedural city street generator implementing Parish & Müller 2001)
- **t-mw/citygen-godot** (Godot port reference)

Original academic reference:
> Yoav I. H. Parish and Pascal Müller. 2001. "Procedural modeling of cities."
> In *Proceedings of the 28th Annual Conference on Computer Graphics and Interactive Techniques (SIGGRAPH '01)*, 301–308.

---

### Upstream MIT License Notice (`t-mw/citygen` & `t-mw/citygen-godot`)

```text
MIT License

Copyright (c) t-mw (citygen / citygen-godot contributors)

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
