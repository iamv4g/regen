# regen_plugin

Analyzer plugin for [regen](../regen). The IDE's analysis server starts it
for a project that registers it; it sends the editor's content to the
project's regen runner, which writes the generated parts while you type,
before you save, and it shows generator diagnostics among the analyzer's.

```yaml
# analysis_options.yaml
plugins:
  regen_plugin:
    git: {url: https://github.com/iamv4g/regen, path: packages/regen_plugin}
```

The project needs regen in its dev_dependencies; the plugin finds the
runner through `.dart_tool/package_config.json`. Details and measurements:
regen's README, "IDE: the analyzer plugin".
