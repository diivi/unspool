<h1><img src="docs/icon.png" width="56" align="absmiddle" alt=""> Unspool</h1>

A quiet journal for the Mac. Your notes are plain Markdown files in a folder you choose.

![A note in Unspool](docs/day.png)

**[Download for Mac](https://github.com/diivi/unspool/releases/latest)** · free · macOS 15+, Apple silicon

![The sidebar: every note by day, a search and a writing chart](docs/app.png)

<table>
  <tr>
    <td><img src="docs/write.gif" alt="Writing"><br>just write</td>
    <td><img src="docs/tags.gif" alt="Tags"><br><code>#tags</code> become pills</td>
  </tr>
  <tr>
    <td><img src="docs/links.gif" alt="Links"><br><code>[[link]]</code> your notes</td>
    <td><img src="docs/people.gif" alt="People"><br><code>@mention</code> people</td>
  </tr>
  <tr>
    <td><img src="docs/search.gif" alt="Search"><br><kbd>⌘K</kbd> finds anything</td>
    <td><img src="docs/paste.gif" alt="Link cards"><br>paste a link, get a card</td>
  </tr>
  <tr>
    <td><img src="docs/goals.gif" alt="Goals"><br>goals, ticked off in your notes</td>
    <td><img src="docs/chart.gif" alt="Writing chart"><br>every day you wrote</td>
  </tr>
</table>

No account, no analytics, no server. Your notes never leave your folder.

## Build from source

Needs Xcode 16+ and [XcodeGen](https://github.com/yonaskolb/XcodeGen).

```sh
make install   # build and copy to /Applications
make test
```

## License

[MIT](LICENSE). The word list for autocorrect has its own license, in `Resources/common-words-LICENSE.txt`.
