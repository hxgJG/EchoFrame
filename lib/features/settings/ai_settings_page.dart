import 'package:flutter/material.dart';

import '../../app/app_state.dart';
import '../../core/ai/ai_client.dart';
import '../../shared/widgets/content_width.dart';

/// 内置大模型配置：歧义排序、失败决策与关键词重解共用这一份设置。
class AiSettingsPage extends StatefulWidget {
  const AiSettingsPage({super.key, required this.state});

  final LumioAppState state;

  @override
  State<AiSettingsPage> createState() => _AiSettingsPageState();
}

class _AiSettingsPageState extends State<AiSettingsPage> {
  static const _maxAddresses = 10;

  late final _name =
      TextEditingController(text: widget.state.settings.aiDisplayName);
  late final _model =
      TextEditingController(text: widget.state.settings.aiModel);
  late final _apiKey =
      TextEditingController(text: widget.state.settings.aiApiKey);
  final _protocol = TextEditingController(text: 'OpenAI Chat Completions');
  late final List<TextEditingController> _addresses = [
    for (final url in widget.state.settings.aiBaseUrls)
      TextEditingController(text: url),
  ];
  var _obscure = true;
  var _loadingModels = false;
  var _testing = false;

  @override
  void dispose() {
    _name.dispose();
    _model.dispose();
    _apiKey.dispose();
    _protocol.dispose();
    for (final controller in _addresses) {
      controller.dispose();
    }
    super.dispose();
  }

  List<String> get _baseUrls => [
        for (final controller in _addresses)
          if (controller.text.trim().isNotEmpty) controller.text.trim(),
      ];

  void _addAddress() {
    if (_addresses.length >= _maxAddresses) {
      _showMessage('最多添加 $_maxAddresses 个地址。');
      return;
    }
    setState(() => _addresses.add(TextEditingController()));
  }

  void _removeAddress(int index) {
    if (_addresses.length == 1) return;
    setState(() {
      _addresses.removeAt(index).dispose();
    });
  }

  /// 公网地址要求 HTTPS，本机与局域网 IP 允许 HTTP。
  String? _validateAddress(String raw) {
    final text = raw.trim();
    if (text.isEmpty) return null;
    final uri = Uri.tryParse(text);
    if (uri == null || uri.host.isEmpty) return '地址格式不正确';
    if (uri.scheme == 'https') return null;
    if (uri.scheme != 'http') return '只支持 http 或 https';
    final host = uri.host.toLowerCase();
    final local = host == 'localhost' ||
        host == '::1' ||
        host == '127.0.0.1' ||
        RegExp(r'^(?:10\.|192\.168\.|172\.(?:1[6-9]|2\d|3[01])\.)')
            .hasMatch(host);
    return local ? null : '公网地址请使用 HTTPS';
  }

  String? _firstAddressError() {
    for (final controller in _addresses) {
      final error = _validateAddress(controller.text);
      if (error != null) return error;
    }
    return null;
  }

  /// 按当前填写的地址与 Key 读取模型列表，选中后写入模型 ID 并保存。
  Future<void> _pickModel() async {
    if (_baseUrls.isEmpty) {
      _showMessage('请先填写服务地址。');
      return;
    }
    final error = _firstAddressError();
    if (error != null) {
      _showMessage(error);
      return;
    }
    setState(() => _loadingModels = true);
    final client = AiClient(
      config: AiConfig(
        enabled: true,
        baseUrls: _baseUrls,
        apiKey: _apiKey.text.trim(),
        model: _model.text.trim(),
      ),
    );
    try {
      final models = await client.listModels();
      if (!mounted) return;
      final selected = await showDialog<String>(
        context: context,
        builder: (context) => _ModelPickerDialog(
          models: models,
          current: _model.text.trim(),
        ),
      );
      if (selected == null || !mounted) return;
      setState(() => _model.text = selected);
      _save(silent: true);
      _showMessage('已选择模型：$selected');
    } on AiException catch (error) {
      _showMessage(error.message);
    } catch (error) {
      _showMessage('获取模型列表失败：$error');
    } finally {
      client.close();
      if (mounted) setState(() => _loadingModels = false);
    }
  }

  /// 用当前填写的配置做一次真实自检，结果用弹窗展示。
  Future<void> _testConnection() async {
    if (_baseUrls.isEmpty) {
      _showMessage('请先填写服务地址。');
      return;
    }
    final error = _firstAddressError();
    if (error != null) {
      _showMessage(error);
      return;
    }
    setState(() => _testing = true);
    final client = AiClient(
      config: AiConfig(
        enabled: true,
        baseUrls: _baseUrls,
        apiKey: _apiKey.text.trim(),
        model: _model.text.trim(),
      ),
      timeout: const Duration(seconds: 30),
    );
    try {
      final result = await client.probe();
      if (!mounted) return;
      await showDialog<void>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(result.healthy ? '连接正常' : '连接失败'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                  '模型：${_model.text.trim().isEmpty ? '未填写' : _model.text.trim()}'),
              const SizedBox(height: 8),
              Text(result.modelError == null
                  ? '模型列表：${result.modelCount} 个 · ${result.modelsLatency.inMilliseconds} ms'
                  : '模型列表：${result.modelError}'),
              const SizedBox(height: 8),
              Text(result.chatOk
                  ? '对话请求：正常 · ${result.chatLatency.inMilliseconds} ms'
                  : '对话请求：${result.chatError ?? '失败'}'),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: const Text('知道了'),
            ),
          ],
        ),
      );
    } catch (error) {
      _showMessage('自检失败：$error');
    } finally {
      client.close();
      if (mounted) setState(() => _testing = false);
    }
  }

  void _showMessage(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(message)));
  }

  void _save({bool silent = false}) {
    final addresses = _baseUrls;
    if (addresses.isEmpty) {
      _showMessage('请至少填写一个服务地址。');
      return;
    }
    final error = _firstAddressError();
    if (error != null) {
      _showMessage(error);
      return;
    }
    final state = widget.state;
    state.setAiDisplayName(_name.text);
    state.setAiBaseUrls(addresses);
    state.setAiModel(_model.text);
    state.setAiApiKey(_apiKey.text);
    if (!mounted || silent) return;
    _showMessage('智能辅助设置已保存。');
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return AnimatedBuilder(
      animation: widget.state,
      builder: (context, _) {
        final settings = widget.state.settings;
        return Scaffold(
          appBar: AppBar(title: const Text('智能辅助')),
          body: SafeArea(
            child: CenteredPageContent(
              child: ListView(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
                children: [
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('开启智能辅助'),
                    subtitle:
                        const Text('用内置大模型判断候选版本、失败后是否继续，以及在搜索无结果时改写一次关键词。'),
                    value: settings.aiAssistEnabled,
                    onChanged: widget.state.setAiAssistEnabled,
                  ),
                  if (!settings.aiConfigured && settings.aiAssistEnabled)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 12),
                      child: Text('还缺少服务地址或模型 ID，完成前仍按规则下载。',
                          style: TextStyle(color: theme.colorScheme.error)),
                    ),
                  const SizedBox(height: 8),
                  _requiredLabel('显示名称'),
                  const SizedBox(height: 6),
                  TextField(
                    controller: _name,
                    decoration: const InputDecoration(
                      hintText: '例如 DeepSeek 官方（私有）',
                      border: OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: 20),
                  Row(
                    children: [
                      Expanded(child: _requiredLabel('服务地址（Base URL）')),
                      TextButton.icon(
                        onPressed: _addAddress,
                        icon: const Icon(Icons.add_rounded, size: 18),
                        label: const Text('添加地址'),
                      ),
                    ],
                  ),
                  for (final (index, controller) in _addresses.indexed) ...[
                    Row(
                      children: [
                        Expanded(
                          child: TextField(
                            controller: controller,
                            decoration: const InputDecoration(
                              hintText: 'https://example.com/v1',
                              border: OutlineInputBorder(),
                            ),
                            autocorrect: false,
                          ),
                        ),
                        if (_addresses.length > 1)
                          IconButton(
                            tooltip: '删除地址',
                            onPressed: () => _removeAddress(index),
                            icon: const Icon(Icons.remove_circle_outline),
                          ),
                      ],
                    ),
                    const SizedBox(height: 8),
                  ],
                  Text(
                    '最多 $_maxAddresses 个地址，连接失败时按填写顺序尝试。'
                    '公网地址使用 HTTPS，本机及局域网 IP 支持 HTTP。',
                    style: theme.textTheme.bodySmall,
                  ),
                  const SizedBox(height: 20),
                  _requiredLabel('API Key'),
                  const SizedBox(height: 6),
                  TextField(
                    controller: _apiKey,
                    decoration: InputDecoration(
                      hintText: '允许匿名访问时可留空',
                      border: const OutlineInputBorder(),
                      suffixIcon: IconButton(
                        tooltip: _obscure ? '显示' : '隐藏',
                        onPressed: () => setState(() => _obscure = !_obscure),
                        icon: Icon(_obscure
                            ? Icons.visibility_outlined
                            : Icons.visibility_off_outlined),
                      ),
                    ),
                    obscureText: _obscure,
                    autocorrect: false,
                  ),
                  const SizedBox(height: 6),
                  Text('只保存在本机设置里，不会写入备份。', style: theme.textTheme.bodySmall),
                  const SizedBox(height: 24),
                  Text('大模型参数', style: theme.textTheme.titleMedium),
                  const SizedBox(height: 12),
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        flex: 53,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            _labelRow(_requiredLabel('接口协议')),
                            const SizedBox(height: 6),
                            TextField(
                              controller: _protocol,
                              readOnly: true,
                              canRequestFocus: false,
                              enableInteractiveSelection: false,
                              style: theme.textTheme.bodyLarge,
                              decoration: const InputDecoration(
                                border: OutlineInputBorder(),
                                contentPadding: EdgeInsets.symmetric(
                                    horizontal: 12, vertical: 18),
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 16),
                      Expanded(
                        flex: 47,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            _labelRow(
                              Row(
                                children: [
                                  _requiredLabel('模型 ID'),
                                  const Spacer(),
                                  TextButton.icon(
                                    onPressed:
                                        _loadingModels ? null : _pickModel,
                                    style: TextButton.styleFrom(
                                      padding: const EdgeInsets.symmetric(
                                          horizontal: 4),
                                      minimumSize: const Size(0, 24),
                                      tapTargetSize:
                                          MaterialTapTargetSize.shrinkWrap,
                                      visualDensity: VisualDensity.compact,
                                    ),
                                    icon: _loadingModels
                                        ? const SizedBox.square(
                                            dimension: 14,
                                            child: CircularProgressIndicator(
                                                strokeWidth: 2))
                                        : const Icon(
                                            Icons.cloud_download_outlined,
                                            size: 16),
                                    label: const Text('获取模型列表'),
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(height: 6),
                            TextField(
                              controller: _model,
                              style: theme.textTheme.bodyLarge,
                              decoration: const InputDecoration(
                                hintText: 'deepseek-chat',
                                border: OutlineInputBorder(),
                                contentPadding: EdgeInsets.symmetric(
                                    horizontal: 12, vertical: 18),
                              ),
                              autocorrect: false,
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 24),
                  FilledButton.tonal(
                    onPressed: () => _save(),
                    child: const Text('保存'),
                  ),
                  const SizedBox(height: 8),
                  OutlinedButton.icon(
                    onPressed: _testing ? null : _testConnection,
                    icon: _testing
                        ? const SizedBox.square(
                            dimension: 16,
                            child: CircularProgressIndicator(strokeWidth: 2))
                        : const Icon(Icons.network_check_rounded, size: 18),
                    label: const Text('测试连接'),
                  ),
                  const SizedBox(height: 16),
                  Text(
                    '开启后，判断候选版本和失败原因时会把歌名、歌手、专辑、时长等元数据发送到上面配置的服务；'
                    '不发送文件、路径或账号信息。请求失败时自动退回固定规则。',
                    style: theme.textTheme.bodySmall,
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  /// 标签行固定在相同高度，让两列输入框在上边缘对齐。
  Widget _labelRow(Widget child) => SizedBox(
        height: 30,
        child: Align(alignment: Alignment.bottomLeft, child: child),
      );

  Widget _requiredLabel(String text) => Text.rich(
        TextSpan(
          text: text,
          children: const [
            TextSpan(text: ' *', style: TextStyle(color: Colors.red)),
          ],
        ),
      );
}

/// 模型列表弹窗：支持按名称搜索过滤。
class _ModelPickerDialog extends StatefulWidget {
  const _ModelPickerDialog({required this.models, required this.current});

  final List<String> models;
  final String current;

  @override
  State<_ModelPickerDialog> createState() => _ModelPickerDialogState();
}

class _ModelPickerDialogState extends State<_ModelPickerDialog> {
  final _search = TextEditingController();
  var _query = '';

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  List<String> get _visible {
    final query = _query.trim().toLowerCase();
    if (query.isEmpty) return widget.models;
    return widget.models
        .where((model) => model.toLowerCase().contains(query))
        .toList(growable: false);
  }

  @override
  Widget build(BuildContext context) {
    final visible = _visible;
    final searching = _query.trim().isNotEmpty;
    return AlertDialog(
      title: Text(searching
          ? '选择模型（${visible.length}/${widget.models.length}）'
          : '选择模型（${widget.models.length} 个）'),
      content: SizedBox(
        width: 400,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: _search,
              autofocus: true,
              decoration: const InputDecoration(
                hintText: '搜索模型',
                prefixIcon: Icon(Icons.search_rounded, size: 20),
                border: OutlineInputBorder(),
                isDense: true,
              ),
              onChanged: (value) => setState(() => _query = value),
            ),
            const SizedBox(height: 12),
            SizedBox(
              height: 340,
              child: visible.isEmpty
                  ? const Center(child: Text('没有匹配的模型'))
                  : ListView.builder(
                      itemCount: visible.length,
                      itemBuilder: (context, index) {
                        final model = visible[index];
                        return ListTile(
                          dense: true,
                          title: Text(model),
                          trailing: model == widget.current
                              ? const Icon(Icons.check_rounded, size: 18)
                              : null,
                          onTap: () => Navigator.of(context).pop(model),
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
      ],
    );
  }
}
