part of '../music_downloader.dart';

class _MusicSearchPage extends StatefulWidget {
  const _MusicSearchPage({
    required this.keyword,
    required this.importSong,
    this.downloadSong,
    required this.saveLyrics,
  });

  final String keyword;
  final ImportDownloadedSong? importSong;
  final DownloadOnlineSong? downloadSong;
  final SaveDownloadedLyrics saveLyrics;

  @override
  State<_MusicSearchPage> createState() => _MusicSearchPageState();
}

class _MusicSearchPageState extends State<_MusicSearchPage> {
  late final _query = TextEditingController(text: widget.keyword);
  var _layout = MusicResultLayout.list;

  @override
  void dispose() {
    _query.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('在线搜索')),
        body: SafeArea(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 1120),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                child: Column(
                  children: [
                    SearchBar(
                      controller: _query,
                      leading: const Icon(Icons.search_rounded),
                      hintText: '搜索歌曲或歌手',
                      textInputAction: TextInputAction.search,
                      onSubmitted: (_) => FocusScope.of(context).unfocus(),
                      onChanged: (_) => setState(() {}),
                    ),
                    const SizedBox(height: 8),
                    Align(
                      alignment: AlignmentDirectional.centerEnd,
                      child: MusicResultLayoutToggle(
                        value: _layout,
                        onChanged: (layout) => setState(() => _layout = layout),
                      ),
                    ),
                    Expanded(
                      child: CustomScrollView(
                        slivers: [
                          OnlineMusicResults(
                            keyword: _query.text.trim(),
                            layout: _layout,
                            importSong: widget.importSong,
                            downloadSong: widget.downloadSong,
                            saveLyrics: widget.saveLyrics,
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
}
