import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:localsend_app/chat/chat_provider.dart';
import 'package:localsend_app/clipboard/clipboard_history_sheet.dart';
import 'package:localsend_app/clipboard/clipboard_sync_provider.dart';
import 'package:localsend_app/config/theme.dart';
import 'package:localsend_app/desktop/drop_shelf_controller.dart';
import 'package:localsend_app/gen/strings.g.dart';
import 'package:localsend_app/model/persistence/color_mode.dart';
import 'package:localsend_app/pages/about/about_page.dart';
import 'package:localsend_app/pages/changelog_page.dart';
import 'package:localsend_app/pages/donation/donation_page.dart';
import 'package:localsend_app/pages/settings/network_interfaces_page.dart';
import 'package:localsend_app/pages/tabs/settings_tab_controller.dart';
import 'package:localsend_app/provider/message_alert_provider.dart';
import 'package:localsend_app/provider/network/server/server_provider.dart';
import 'package:localsend_app/provider/persistence_provider.dart';
import 'package:localsend_app/provider/settings_provider.dart';
import 'package:localsend_app/provider/update_provider.dart';
import 'package:localsend_app/provider/version_provider.dart';
import 'package:localsend_app/remote/widgets/remote_settings_section.dart';
import 'package:localsend_app/ui/linksend_motion.dart';
import 'package:localsend_app/util/alias_generator.dart';
import 'package:localsend_app/util/device_type_ext.dart';
import 'package:localsend_app/util/i18n.dart';
import 'package:localsend_app/util/native/device_info_helper.dart';
import 'package:localsend_app/util/native/macos_channel.dart';
import 'package:localsend_app/util/native/media_cache_cleaner.dart';
import 'package:localsend_app/util/native/pick_directory_path.dart';
import 'package:localsend_app/util/native/platform_check.dart';
import 'package:localsend_app/widget/custom_dropdown_button.dart';
import 'package:localsend_app/widget/dialogs/encryption_disabled_notice.dart';
import 'package:localsend_app/widget/dialogs/pin_dialog.dart';
import 'package:localsend_app/widget/dialogs/quick_save_from_favorites_notice.dart';
import 'package:localsend_app/widget/dialogs/quick_save_notice.dart';
import 'package:localsend_app/widget/dialogs/text_field_tv.dart';
import 'package:localsend_app/widget/dialogs/text_field_with_actions.dart';
import 'package:localsend_app/widget/dialogs/update_dialog.dart';
import 'package:localsend_app/widget/labeled_checkbox.dart';
import 'package:localsend_app/widget/local_send_logo.dart';
import 'package:localsend_app/widget/responsive_list_view.dart';
import 'package:localsend_isolates/constants.dart';
import 'package:localsend_isolates/model/device.dart';
import 'package:refena_flutter/refena_flutter.dart';
import 'package:routerino/routerino.dart';
import 'package:url_launcher/url_launcher.dart';

class SettingsTab extends StatelessWidget {
  const SettingsTab();

  @override
  Widget build(BuildContext context) {
    return ViewModelBuilder(
      provider: (ref) => settingsTabControllerProvider,
      builder: (context, vm) {
        final ref = context.ref;
        return ResponsiveListView(
          padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 40),
          children: [
            Padding(
              padding: const EdgeInsets.only(left: 8),
              child: Text(t.settingsTab.title, style: Theme.of(context).textTheme.titleLarge, textAlign: TextAlign.center),
            ),
            const SizedBox(height: 30),
            _SettingsSection(
              title: t.settingsTab.general.title,
              children: [
                _SettingsEntry(
                  label: t.settingsTab.general.brightness,
                  child: CustomDropdownButton<ThemeMode>(
                    value: vm.settings.theme,
                    items: vm.themeModes.map((theme) {
                      return DropdownMenuItem(
                        value: theme,
                        alignment: Alignment.center,
                        child: Text(theme.humanName),
                      );
                    }).toList(),
                    onChanged: (theme) => vm.onChangeTheme(context, theme),
                  ),
                ),
                _SettingsEntry(
                  label: t.settingsTab.general.color,
                  child: CustomDropdownButton<ColorMode>(
                    value: vm.settings.colorMode,
                    items: vm.colorModes.map((colorMode) {
                      return DropdownMenuItem(
                        value: colorMode,
                        alignment: Alignment.center,
                        child: Text(colorMode.humanName, overflow: TextOverflow.ellipsis),
                      );
                    }).toList(),
                    onChanged: (colorMode) => vm.onChangeColorMode(context, colorMode),
                  ),
                ),
                _ButtonEntry(
                  label: t.settingsTab.general.language,
                  buttonLabel: vm.settings.locale?.getLocaleName() ?? t.settingsTab.general.languageOptions.system,
                  onTap: () => vm.onTapLanguage(context),
                ),
                if (checkPlatformIsDesktop()) ...[
                  _BooleanEntry(
                    label: t.settingsTab.general.alwaysOnTop,
                    value: checkPlatformIsNotWaylandDesktop() && vm.settings.alwaysOnTop,
                    description: checkPlatformIsNotWaylandDesktop() ? null : t.settingsTab.general.alwaysOnTopUnavailable,
                    onChanged: checkPlatformIsNotWaylandDesktop()
                        ? (b) async {
                            await ref.notifier(settingsProvider).setAlwaysOnTop(b);
                          }
                        : null,
                  ),

                  /// Wayland does window position handling, so there's no need for it. See [https://github.com/localsend/localsend/issues/544]
                  if (vm.advanced && checkPlatformIsNotWaylandDesktop())
                    _BooleanEntry(
                      label: defaultTargetPlatform == TargetPlatform.windows
                          ? t.settingsTab.general.saveWindowPlacementWindows
                          : t.settingsTab.general.saveWindowPlacement,
                      value: vm.settings.saveWindowPlacement,
                      onChanged: (b) async {
                        await ref.notifier(settingsProvider).setSaveWindowPlacement(b);
                      },
                    ),
                  if (checkPlatformHasTray()) ...[
                    _SettingsEntry(
                      label: '点击关闭按钮时',
                      child: CustomDropdownButton<bool>(
                        value: vm.settings.minimizeToTray,
                        items: const [
                          DropdownMenuItem(
                            value: true,
                            alignment: Alignment.center,
                            child: Text('退出到右下角任务栏', overflow: TextOverflow.ellipsis),
                          ),
                          DropdownMenuItem(
                            value: false,
                            alignment: Alignment.center,
                            child: Text('直接关闭程序', overflow: TextOverflow.ellipsis),
                          ),
                        ],
                        onChanged: (b) async {
                          await ref.notifier(settingsProvider).setMinimizeToTray(b);
                        },
                      ),
                    ),
                  ],
                  if (checkPlatformIsDesktop()) ...[
                    _BooleanEntry(
                      label: t.settingsTab.general.launchAtStartup,
                      value: vm.autoStart,
                      onChanged: (_) => vm.onToggleAutoStart(context),
                    ),
                    Visibility(
                      visible: vm.autoStart,
                      maintainAnimation: true,
                      maintainState: true,
                      child: AnimatedOpacity(
                        opacity: vm.autoStart ? 1.0 : 0.0,
                        duration: const Duration(milliseconds: 500),
                        child: _BooleanEntry(
                          label: t.settingsTab.general.launchMinimized,
                          value: vm.autoStartLaunchHidden,
                          onChanged: (_) => vm.onToggleAutoStartLaunchHidden(context),
                        ),
                      ),
                    ),
                  ],
                  if (vm.advanced && checkPlatform([TargetPlatform.windows])) ...[
                    _BooleanEntry(
                      label: t.settingsTab.general.showInContextMenu,
                      value: vm.showInContextMenu,
                      onChanged: (_) => vm.onToggleShowInContextMenu(context),
                    ),
                  ],
                  if (vm.advanced && checkPlatform([TargetPlatform.linux])) ...[
                    _BooleanEntry(
                      label: t.settingsTab.general.softwareRendering,
                      description: t.settingsTab.general.softwareRenderingDescription,
                      value: vm.softwareRendering,
                      onChanged: (_) => vm.onToggleSoftwareRendering(context),
                    ),
                  ],
                ],
                _BooleanEntry(
                  label: t.settingsTab.general.animations,
                  value: vm.settings.enableAnimations,
                  onChanged: (b) async {
                    await ref.notifier(settingsProvider).setEnableAnimations(b);
                  },
                ),
              ],
            ),
            const _MessageAlertSettingsSection(),
            const _ClipboardSyncSettingsSection(),
            const RemoteSettingsSection(),
            if (checkPlatform([TargetPlatform.windows])) const _DropShelfSettingsSection(),
            if (checkPlatform([TargetPlatform.android])) const _AndroidStorageAndQuickSendSection(),
            _SettingsSection(
              title: t.settingsTab.receive.title,
              children: [
                _BooleanEntry(
                  label: t.settingsTab.receive.quickSave,
                  value: vm.settings.quickSave,
                  onChanged: (b) async {
                    final old = vm.settings.quickSave;
                    await ref.notifier(settingsProvider).setQuickSave(b);
                    if (b) {
                      await ref.notifier(settingsProvider).setQuickSaveFromFavorites(false);
                    }
                    if (!old && b && context.mounted) {
                      await QuickSaveNotice.open(context);
                    }
                  },
                ),
                _BooleanEntry(
                  label: t.settingsTab.receive.quickSaveFromFavorites,
                  value: vm.settings.quickSaveFromFavorites,
                  onChanged: (b) async {
                    final old = vm.settings.quickSaveFromFavorites;
                    await ref.notifier(settingsProvider).setQuickSaveFromFavorites(b);
                    if (b) {
                      await ref.notifier(settingsProvider).setQuickSave(false);
                    }
                    if (!old && b && context.mounted) {
                      await QuickSaveFromFavoritesNotice.open(context);
                    }
                  },
                ),
                _BooleanEntry(
                  label: t.settingsTab.receive.requirePin,
                  value: vm.settings.receivePin != null,
                  onChanged: (b) async {
                    final currentPIN = vm.settings.receivePin;
                    if (currentPIN != null) {
                      await ref.notifier(settingsProvider).setReceivePin(null);
                    } else {
                      final String? newPin = await showDialog<String>(
                        context: context,
                        builder: (_) => const PinDialog(
                          obscureText: false,
                          generateRandom: false,
                        ),
                      );

                      if (newPin != null && newPin.isNotEmpty) {
                        await ref.notifier(settingsProvider).setReceivePin(newPin);
                      }
                    }

                    // The pin is enforced by the Rust server, so it needs a restart.
                    if (ref.read(serverProvider) != null) {
                      await ref.notifier(serverProvider).restartServerFromSettings();
                    }
                  },
                ),
                if (checkPlatformWithFileSystem())
                  _SettingsEntry(
                    label: t.settingsTab.receive.destination,
                    child: TextButton(
                      style: TextButton.styleFrom(
                        backgroundColor: Theme.of(context).inputDecorationTheme.fillColor,
                        shape: RoundedRectangleBorder(borderRadius: Theme.of(context).inputDecorationTheme.borderRadius),
                        foregroundColor: Theme.of(context).colorScheme.onSurface,
                      ),
                      onPressed: () async {
                        if (vm.settings.destination != null) {
                          await ref.notifier(settingsProvider).setDestination(null);
                          if (defaultTargetPlatform == TargetPlatform.macOS) {
                            await removeExistingDestinationAccess();
                          }
                          return;
                        }

                        final directory = await pickDirectoryPath();
                        if (directory != null) {
                          if (defaultTargetPlatform == TargetPlatform.macOS) {
                            await persistDestinationFolderAccess(directory);
                          }
                          await ref.notifier(settingsProvider).setDestination(directory);
                        }
                      },
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: 5),
                        child: Text(vm.settings.destination ?? t.settingsTab.receive.downloads, style: Theme.of(context).textTheme.titleMedium),
                      ),
                    ),
                  ),
                if (checkPlatformWithGallery())
                  _BooleanEntry(
                    label: t.settingsTab.receive.saveToGallery,
                    value: vm.settings.saveToGallery,
                    onChanged: (b) async {
                      await ref.notifier(settingsProvider).setSaveToGallery(b);
                    },
                  ),
                _BooleanEntry(
                  label: t.settingsTab.receive.autoFinish,
                  value: vm.settings.autoFinish,
                  onChanged: (b) async {
                    await ref.notifier(settingsProvider).setAutoFinish(b);
                  },
                ),
                _BooleanEntry(
                  label: t.settingsTab.receive.saveToHistory,
                  value: vm.settings.saveToHistory,
                  onChanged: (b) async {
                    await ref.notifier(settingsProvider).setSaveToHistory(b);
                  },
                ),
                if (vm.advanced)
                  _BooleanEntry(
                    label: t.settingsTab.receive.verifyChecksums,
                    value: vm.settings.verifyChecksums,
                    onChanged: (b) async {
                      await ref.notifier(settingsProvider).setVerifyChecksums(b);

                      // The checksums are verified by the Rust server, so it needs a restart.
                      if (ref.read(serverProvider) != null) {
                        await ref.notifier(serverProvider).restartServerFromSettings();
                      }
                    },
                  ),
              ],
            ),
            if (vm.advanced)
              _SettingsSection(
                title: t.settingsTab.send.title,
                children: [
                  _BooleanEntry(
                    label: t.settingsTab.send.shareViaLinkAutoAccept,
                    value: vm.settings.shareViaLinkAutoAccept,
                    onChanged: (b) async {
                      await ref.notifier(settingsProvider).setShareViaLinkAutoAccept(b);
                    },
                  ),
                  _BooleanEntry(
                    label: t.settingsTab.send.createChecksums,
                    value: vm.settings.createChecksums,
                    onChanged: (b) async {
                      await ref.notifier(settingsProvider).setCreateChecksums(b);
                    },
                  ),
                ],
              ),
            _SettingsSection(
              title: t.settingsTab.network.title,
              children: [
                AnimatedCrossFade(
                  crossFadeState:
                      vm.serverState != null &&
                          (vm.serverState!.alias != vm.settings.alias ||
                              vm.serverState!.port != vm.settings.port ||
                              vm.serverState!.https != vm.settings.https)
                      ? CrossFadeState.showSecond
                      : CrossFadeState.showFirst,
                  duration: const Duration(milliseconds: 200),
                  alignment: Alignment.topLeft,
                  firstChild: Container(),
                  secondChild: Padding(
                    padding: const EdgeInsets.only(bottom: 15),
                    child: Text(t.settingsTab.network.needRestart, style: TextStyle(color: Theme.of(context).colorScheme.warning)),
                  ),
                ),
                _SettingsEntry(
                  label: '${t.settingsTab.network.server}${vm.serverState == null ? ' (${t.general.offline})' : ''}',
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: Theme.of(context).inputDecorationTheme.fillColor,
                      borderRadius: Theme.of(context).inputDecorationTheme.borderRadius,
                    ),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                      children: [
                        if (vm.serverState == null)
                          Tooltip(
                            message: t.general.start,
                            child: TextButton(
                              style: TextButton.styleFrom(foregroundColor: Theme.of(context).colorScheme.onSurface, iconSize: 24),
                              onPressed: () => vm.onTapStartServer(context),
                              child: const Icon(Icons.play_arrow),
                            ),
                          )
                        else
                          Tooltip(
                            message: t.general.restart,
                            child: TextButton(
                              style: TextButton.styleFrom(foregroundColor: Theme.of(context).colorScheme.onSurface, iconSize: 24),
                              onPressed: () => vm.onTapRestartServer(context),
                              child: const Icon(Icons.refresh),
                            ),
                          ),
                        Tooltip(
                          message: t.general.stop,
                          child: TextButton(
                            style: TextButton.styleFrom(foregroundColor: Theme.of(context).colorScheme.onSurface, iconSize: 24),
                            onPressed: vm.serverState == null ? null : vm.onTapStopServer,
                            child: const Icon(Icons.stop),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                _SettingsEntry(
                  label: t.settingsTab.network.alias,
                  child: TextFieldWithActions(
                    name: t.settingsTab.network.alias,
                    controller: vm.aliasController,
                    allowEmpty: false,
                    onSubmitted: (confirmedAlias) async {
                      final alias = confirmedAlias.trim();
                      vm.aliasController.text = alias;
                      await ref.notifier(settingsProvider).setAlias(alias);
                    },
                    actions: [
                      Tooltip(
                        message: t.settingsTab.network.generateRandomAlias,
                        child: IconButton(
                          onPressed: () {
                            final randomAlias = generateRandomAlias();
                            vm.aliasController.text = randomAlias;
                          },
                          icon: const Icon(Icons.casino),
                        ),
                      ),
                      Builder(
                        builder: (dialogContext) => Tooltip(
                          message: t.settingsTab.network.useSystemName,
                          child: IconButton(
                            onPressed: () async {
                              final systemName = await getDeviceName();
                              if (systemName == null || !dialogContext.mounted) {
                                return;
                              }

                              final isDialogOpen = ModalRoute.of(dialogContext)?.isCurrent ?? false;
                              if (!isDialogOpen) {
                                return;
                              }

                              vm.aliasController.text = systemName;
                            },
                            icon: const Icon(Icons.desktop_windows_rounded),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                if (vm.advanced)
                  _SettingsEntry(
                    label: t.settingsTab.network.deviceType,
                    child: CustomDropdownButton<DeviceType>(
                      value: vm.deviceInfo.deviceType,
                      items: DeviceType.values.map((type) {
                        return DropdownMenuItem(
                          value: type,
                          alignment: Alignment.center,
                          child: Icon(type.icon),
                        );
                      }).toList(),
                      onChanged: (type) async {
                        await ref.notifier(settingsProvider).setDeviceType(type);
                      },
                    ),
                  ),
                if (vm.advanced)
                  _SettingsEntry(
                    label: t.settingsTab.network.deviceModel,
                    child: TextFieldTv(
                      name: t.settingsTab.network.deviceModel,
                      controller: vm.deviceModelController,
                      onChanged: (s) async {
                        await ref.notifier(settingsProvider).setDeviceModel(s);
                      },
                    ),
                  ),
                if (vm.advanced)
                  _SettingsEntry(
                    label: t.settingsTab.network.port,
                    child: TextFieldTv(
                      name: t.settingsTab.network.port,
                      controller: vm.portController,
                      onChanged: (s) async {
                        final port = int.tryParse(s);
                        if (port != null) {
                          await ref.notifier(settingsProvider).setPort(port);
                        }
                      },
                    ),
                  ),
                if (vm.advanced)
                  _ButtonEntry(
                    label: t.settingsTab.network.network,
                    buttonLabel: switch (vm.settings.networkWhitelist != null || vm.settings.networkBlacklist != null) {
                      true => t.settingsTab.network.networkOptions.filtered,
                      false => t.settingsTab.network.networkOptions.all,
                    },
                    onTap: () async {
                      await context.push(() => const NetworkInterfacesPage());
                    },
                  ),
                if (vm.advanced)
                  _SettingsEntry(
                    label: t.settingsTab.network.discoveryTimeout,
                    child: TextFieldTv(
                      name: t.settingsTab.network.discoveryTimeout,
                      controller: vm.timeoutController,
                      onChanged: (s) async {
                        final timeout = int.tryParse(s);
                        if (timeout != null) {
                          await ref.notifier(settingsProvider).setDiscoveryTimeout(timeout);
                        }
                      },
                    ),
                  ),
                if (vm.advanced)
                  _BooleanEntry(
                    label: t.settingsTab.network.encryption,
                    value: vm.settings.https,
                    onChanged: (b) async {
                      final old = vm.settings.https;
                      await ref.notifier(settingsProvider).setHttps(b);
                      if (old && !b && context.mounted) {
                        await EncryptionDisabledNotice.open(context);
                      }
                    },
                  ),
                if (vm.advanced)
                  _SettingsEntry(
                    label: t.settingsTab.network.multicastGroup,
                    child: TextFieldTv(
                      name: t.settingsTab.network.multicastGroup,
                      controller: vm.multicastController,
                      onChanged: (s) async {
                        await ref.notifier(settingsProvider).setMulticastGroup(s);
                      },
                    ),
                  ),
                AnimatedCrossFade(
                  crossFadeState: vm.settings.port != defaultPort ? CrossFadeState.showSecond : CrossFadeState.showFirst,
                  duration: const Duration(milliseconds: 200),
                  alignment: Alignment.topLeft,
                  firstChild: Container(),
                  secondChild: Padding(
                    padding: const EdgeInsets.only(bottom: 15),
                    child: Text(
                      t.settingsTab.network.portWarning(defaultPort: defaultPort),
                      style: const TextStyle(color: Colors.grey),
                    ),
                  ),
                ),
                AnimatedCrossFade(
                  crossFadeState: vm.settings.multicastGroup != defaultMulticastGroup ? CrossFadeState.showSecond : CrossFadeState.showFirst,
                  duration: const Duration(milliseconds: 200),
                  alignment: Alignment.topLeft,
                  firstChild: Container(),
                  secondChild: Padding(
                    padding: const EdgeInsets.only(bottom: 15),
                    child: Text(
                      t.settingsTab.network.multicastGroupWarning(defaultMulticast: defaultMulticastGroup),
                      style: const TextStyle(color: Colors.grey),
                    ),
                  ),
                ),
              ],
            ),
            const _AppUpdateSettingsSection(),
            _SettingsSection(
              title: t.settingsTab.other.title,
              padding: const EdgeInsets.only(bottom: 0),
              children: [
                _ButtonEntry(
                  label: t.aboutPage.title,
                  buttonLabel: t.general.open,
                  onTap: () async {
                    await context.push(() => const AboutPage());
                  },
                ),
                _ButtonEntry(
                  label: t.settingsTab.other.support,
                  buttonLabel: t.settingsTab.other.donate,
                  onTap: () async {
                    await context.push(() => const DonationPage());
                  },
                ),
                _ButtonEntry(
                  label: t.settingsTab.other.privacyPolicy,
                  buttonLabel: t.general.open,
                  onTap: () async {
                    await context.push(() => const PrivacyPolicyPage());
                  },
                ),
                if (checkPlatform([TargetPlatform.iOS, TargetPlatform.macOS]))
                  _ButtonEntry(
                    label: t.settingsTab.other.termsOfUse,
                    buttonLabel: t.general.open,
                    onTap: () async {
                      await launchUrl(
                        Uri.parse('https://www.apple.com/legal/internet-services/itunes/dev/stdeula/'),
                        mode: LaunchMode.externalApplication,
                      );
                    },
                  ),
              ],
            ),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                LabeledCheckbox(
                  label: t.settingsTab.advancedSettings,
                  value: vm.advanced,
                  labelFirst: true,
                  onChanged: (b) async {
                    vm.onTapAdvanced(b == true);
                    await ref.notifier(settingsProvider).setAdvancedSettingsEnabled(b == true);
                  },
                ),
                const SizedBox(width: 10),
              ],
            ),
            const SizedBox(height: 20),
            const LocalSendLogo(withText: true),
            const SizedBox(height: 5),
            ref
                .watch(versionProvider)
                .maybeWhen(
                  data: (version) => Text(
                    'Version: ${version.combinedString}',
                    textAlign: TextAlign.center,
                  ),
                  orElse: () => Container(),
                ),
            Text(
              '© ${DateTime.now().year} LinkSend · Luke',
              textAlign: TextAlign.center,
            ),
            Center(
              child: TextButton.icon(
                style: TextButton.styleFrom(
                  foregroundColor: Theme.of(context).colorScheme.onSurface,
                ),
                onPressed: () async {
                  await context.push(() => const ChangelogPage());
                },
                icon: const Icon(Icons.history),
                label: Text(t.changelogPage.title),
              ),
            ),
            const SizedBox(height: 80),
          ],
        );
      },
    );
  }
}

class _SettingsEntry extends StatelessWidget {
  final String label;
  final Widget child;

  const _SettingsEntry({required this.label, required this.child});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 15),
      child: Row(
        children: [
          Expanded(
            child: Text(label),
          ),
          const SizedBox(width: 10),
          SizedBox(
            width: 150,
            child: child,
          ),
        ],
      ),
    );
  }
}

/// A specialized version of [_SettingsEntry] with a spring-animated pill switch.
class _BooleanEntry extends StatelessWidget {
  final String label;
  final bool value;
  final ValueChanged<bool>? onChanged;
  final String? description;

  const _BooleanEntry({
    required this.label,
    required this.value,
    required this.onChanged,
    this.description,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(label, style: theme.textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w500)),
                if (description != null) ...[
                  const SizedBox(height: 2),
                  Text(
                    description!,
                    style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(width: 14),
          SpringSwitch(
            value: value,
            onChanged: onChanged,
          ),
        ],
      ),
    );
  }
}

/// A specialized version of [_SettingsEntry] with a glass-tinted pill button.
class _ButtonEntry extends StatelessWidget {
  final String label;
  final String buttonLabel;
  final void Function() onTap;

  const _ButtonEntry({
    required this.label,
    required this.buttonLabel,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final glass = LinkSendGlassColors.of(context);
    return _SettingsEntry(
      label: label,
      child: TactilePress(
        scale: 0.96,
        child: TextButton(
          style: TextButton.styleFrom(
            backgroundColor: glass.accent.withValues(alpha: theme.brightness == Brightness.dark ? 0.14 : 0.10),
            side: BorderSide(color: glass.accent.withValues(alpha: 0.32)),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
            foregroundColor: glass.accent,
          ),
          onPressed: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Text(
              buttonLabel,
              style: theme.textTheme.labelLarge?.copyWith(
                color: glass.accent,
                fontWeight: FontWeight.w600,
              ),
              textAlign: TextAlign.center,
            ),
          ),
        ),
      ),
    );
  }
}

class _SettingsSection extends StatelessWidget {
  final String title;
  final List<Widget> children;
  final EdgeInsets padding;

  const _SettingsSection({
    required this.title,
    required this.children,
    this.padding = const EdgeInsets.only(bottom: 14),
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final glass = LinkSendGlassColors.of(context);
    return Padding(
      padding: padding,
      child: LinkSendGlassSurface(
        enableBlur: false,
        borderRadius: BorderRadius.circular(16),
        padding: const EdgeInsets.only(left: 16, right: 16, top: 16, bottom: 2),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  width: 3,
                  height: 14,
                  decoration: BoxDecoration(
                    color: glass.accent,
                    borderRadius: BorderRadius.circular(999),
                  ),
                ),
                const SizedBox(width: 8),
                Text(
                  title,
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w700,
                    letterSpacing: 0.1,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            ...children,
          ],
        ),
      ),
    );
  }
}

class _DropShelfSettingsSection extends StatefulWidget {
  const _DropShelfSettingsSection();

  @override
  State<_DropShelfSettingsSection> createState() => _DropShelfSettingsSectionState();
}

class _DropShelfSettingsSectionState extends State<_DropShelfSettingsSection> with Refena {
  late bool _enabled;
  late String _edge;

  @override
  void initState() {
    super.initState();
    final persistence = ref.read(persistenceProvider);
    _enabled = persistence.getEnableDropShelf();
    _edge = persistence.getDropShelfEdge();
  }

  @override
  Widget build(BuildContext context) {
    return _SettingsSection(
      title: '桌面悬浮投放窗',
      children: [
        _BooleanEntry(
          label: '屏幕边缘吸附悬浮窗',
          description: '拖入文件、截图或网页图片到屏幕边缘即可直发常用设备或扫码快传',
          value: _enabled,
          onChanged: (value) async {
            setState(() => _enabled = value);
            await DropShelfController.instance.setEnabled(value);
          },
        ),
        if (_enabled)
          _SettingsEntry(
            label: '吸附边缘位置',
            child: CustomDropdownButton<String>(
              value: _edge,
              items: const [
                DropdownMenuItem(
                  value: kDropShelfEdgeRight,
                  alignment: Alignment.center,
                  child: Text('屏幕右侧'),
                ),
                DropdownMenuItem(
                  value: kDropShelfEdgeLeft,
                  alignment: Alignment.center,
                  child: Text('屏幕左侧'),
                ),
              ],
              onChanged: (edge) async {
                setState(() => _edge = edge);
                await DropShelfController.instance.setEdge(edge);
              },
            ),
          ),
      ],
    );
  }
}

class _AndroidStorageAndQuickSendSection extends StatefulWidget {
  const _AndroidStorageAndQuickSendSection();

  @override
  State<_AndroidStorageAndQuickSendSection> createState() => _AndroidStorageAndQuickSendSectionState();
}

class _AndroidStorageAndQuickSendSectionState extends State<_AndroidStorageAndQuickSendSection> with Refena {
  MediaCacheStats _stats = MediaCacheStats.zero;
  bool _loadingStats = true;
  bool _cleaning = false;
  String _selectedQuickTarget = '';

  @override
  void initState() {
    super.initState();
    _selectedQuickTarget = ref.read(persistenceProvider).getQuickSendTargetFingerprint() ?? '';
    unawaited(_refreshStats());
  }

  Future<void> _refreshStats() async {
    if (mounted) {
      setState(() => _loadingStats = true);
    }
    final stats = await inspectPrivateMediaCache();
    if (mounted) {
      setState(() {
        _stats = stats;
        _loadingStats = false;
      });
    }
  }

  Future<void> _runClean({Duration? olderThan}) async {
    if (_cleaning) return;
    setState(() => _cleaning = true);
    try {
      final result = await cleanPrivateMediaCacheWithStats(olderThan: olderThan);
      await _refreshStats();
      if (mounted) {
        final msg = result.deletedCount > 0
            ? '已清理 ${result.deletedCount} 个私有副本，释放 ${formatMediaCacheBytes(result.freedBytes)}'
            : '当前没有符合条件的可清理副本';
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
      }
    } finally {
      if (mounted) {
        setState(() => _cleaning = false);
      }
    }
  }

  Future<void> _confirmCleanAll() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('清理全部私有媒体副本'),
        content: const Text('仅清理应用内部缓存副本，不会影响聊天记录，也不会删除已保存到系统相册的照片和视频。正在传输中的文件将自动跳过。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('确认清理'),
          ),
        ],
      ),
    );
    if (confirmed == true) {
      await _runClean();
    }
  }

  @override
  Widget build(BuildContext context) {
    final trustedPeers = ref.watch(chatProvider).peers.values.where((p) => p.trusted).toList()
      ..sort((a, b) {
        if (a.favorite != b.favorite) return a.favorite ? -1 : 1;
        final at = a.lastMessageAt?.millisecondsSinceEpoch ?? 0;
        final bt = b.lastMessageAt?.millisecondsSinceEpoch ?? 0;
        if (at != bt) return bt.compareTo(at);
        return a.alias.toLowerCase().compareTo(b.alias.toLowerCase());
      });

    final validTarget = trustedPeers.any((p) => p.fingerprint == _selectedQuickTarget) ? _selectedQuickTarget : '';

    return Column(
      children: [
        _SettingsSection(
          title: '存储与媒体',
          children: [
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: Text(
                _loadingStats
                    ? '正在统计应用私有媒体副本占用...'
                    : '应用私有媒体副本：${_stats.formattedTotalSize}（共 ${_stats.fileCount} 个文件，接收 ${_stats.receivedCount} / 发送 ${_stats.sentCount}）',
                style: Theme.of(context).textTheme.bodyMedium,
              ),
            ),
            _ButtonEntry(
              label: '清理 30 天前的媒体副本',
              buttonLabel: _cleaning ? '清理中...' : '清理旧副本',
              onTap: _cleaning ? () {} : () => unawaited(_runClean(olderThan: const Duration(days: 30))),
            ),
            _ButtonEntry(
              label: '清理全部私有副本（保留相册与聊天记录）',
              buttonLabel: _cleaning ? '清理中...' : '一键清理',
              onTap: _cleaning ? () {} : () => unawaited(_confirmCleanAll()),
            ),
          ],
        ),
        _SettingsSection(
          title: '快捷发送与通知栏磁贴',
          children: [
            _SettingsEntry(
              label: '快捷发送默认目标设备',
              child: CustomDropdownButton<String>(
                value: validTarget,
                items: [
                  const DropdownMenuItem(
                    value: '',
                    alignment: Alignment.center,
                    child: Text('自动（最近互动的电脑端）'),
                  ),
                  ...trustedPeers.map(
                    (peer) => DropdownMenuItem(
                      value: peer.fingerprint,
                      alignment: Alignment.center,
                      child: Text(peer.alias, overflow: TextOverflow.ellipsis),
                    ),
                  ),
                ],
                onChanged: (fp) async {
                  setState(() => _selectedQuickTarget = fp);
                  await ref.read(persistenceProvider).setQuickSendTargetFingerprint(fp.isEmpty ? null : fp);
                },
              ),
            ),
          ],
        ),
      ],
    );
  }
}

class _MessageAlertSettingsSection extends StatelessWidget {
  const _MessageAlertSettingsSection();

  @override
  Widget build(BuildContext context) {
    final alertState = context.ref.watch(messageAlertProvider);
    final alertNotifier = context.ref.notifier(messageAlertProvider);
    final isAndroid = checkPlatform([TargetPlatform.android]);

    return _SettingsSection(
      title: '消息提醒',
      children: [
        if (isAndroid) ...[
          _BooleanEntry(
            label: '声音提醒',
            description: '收到新消息或文件时播放提示音',
            value: alertState.soundEnabled,
            onChanged: (value) async {
              await alertNotifier.setSoundEnabled(value);
              if (value) {
                unawaited(alertNotifier.previewAlert(sound: true, vibrate: false));
              }
            },
          ),
          _BooleanEntry(
            label: '震动提醒',
            description: '收到新消息或文件时触发震动反馈',
            value: alertState.vibrationEnabled,
            onChanged: (value) async {
              await alertNotifier.setVibrationEnabled(value);
              if (value) {
                unawaited(alertNotifier.previewAlert(sound: false, vibrate: true));
              }
            },
          ),
          if (alertState.soundEnabled || alertState.vibrationEnabled)
            _ButtonEntry(
              label: '测试当前提醒效果',
              buttonLabel: '测试提醒',
              onTap: () {
                unawaited(alertNotifier.previewAlert());
              },
            ),
        ] else ...[
          _BooleanEntry(
            label: '收到消息声音提醒',
            description: '收到文字、链接、图片或文件消息时播放提示音',
            value: alertState.soundEnabled,
            onChanged: (value) async {
              await alertNotifier.setSoundEnabled(value);
              if (value) {
                unawaited(alertNotifier.previewAlert(sound: true, vibrate: false));
              }
            },
          ),
          if (alertState.soundEnabled)
            _ButtonEntry(
              label: '试听消息提示音',
              buttonLabel: '试听',
              onTap: () {
                unawaited(alertNotifier.previewAlert(sound: true, vibrate: false));
              },
            ),
        ],
      ],
    );
  }
}

class _ClipboardSyncSettingsSection extends StatelessWidget {
  const _ClipboardSyncSettingsSection();

  @override
  Widget build(BuildContext context) {
    final clipState = context.ref.watch(clipboardSyncProvider);
    final clipNotifier = context.ref.notifier(clipboardSyncProvider);

    return _SettingsSection(
      title: '剪贴板同步与历史',
      children: [
        _BooleanEntry(
          label: '跨端实时剪贴板同步',
          description: '在已配对设备间一端复制、另一端直接粘贴（端到端加密传输）',
          value: clipState.syncEnabled,
          onChanged: (value) async {
            await clipNotifier.setSyncEnabled(value);
          },
        ),
        _BooleanEntry(
          label: '同步复制的密码',
          description: '密码管理器复制的密码默认不传输，开启后才会在已配对设备间同步',
          value: clipState.syncPasswords,
          onChanged: (value) async {
            await clipNotifier.setSyncPasswords(value);
          },
        ),
        _BooleanEntry(
          label: '开启加密剪贴板历史',
          description: '本地加密保存最近 50 条记录，一次性验证码与密码绝不进入历史',
          value: clipState.historyEnabled,
          onChanged: (value) async {
            await clipNotifier.setHistoryEnabled(value);
          },
        ),
        _ButtonEntry(
          label: '加密剪贴板历史 (${clipState.history.length})',
          buttonLabel: '查看加密历史',
          onTap: () {
            unawaited(showClipboardHistorySheet(context: context));
          },
        ),
        if (clipState.history.isNotEmpty)
          _ButtonEntry(
            label: '清除所有本地加密剪贴板记录',
            buttonLabel: '清空历史',
            onTap: () async {
              await clipNotifier.clearHistory();
            },
          ),
      ],
    );
  }
}

class _AppUpdateSettingsSection extends StatelessWidget {
  const _AppUpdateSettingsSection();

  @override
  Widget build(BuildContext context) {
    final updateState = context.ref.watch(appUpdateProvider);
    final updateNotifier = context.ref.notifier(appUpdateProvider);
    final versionAsync = context.ref.watch(versionProvider);
    final currentVersionText = versionAsync.maybeWhen(
      data: (v) => 'v${v.version}',
      orElse: () => '',
    );

    final String statusLabel;
    final String buttonLabel;
    switch (updateState.status) {
      case AppUpdateStatus.checking:
        statusLabel = '正在检查更新...';
        buttonLabel = '检查中';
      case AppUpdateStatus.upToDate:
        statusLabel = '当前已是最新版本${currentVersionText.isNotEmpty ? ' ($currentVersionText)' : ''}';
        buttonLabel = '重新检查';
      case AppUpdateStatus.available:
        statusLabel = '发现新版本 v${updateState.release?.version ?? ''}';
        buttonLabel = '立即更新';
      case AppUpdateStatus.downloading:
        final pct = updateState.downloadProgress;
        statusLabel = pct != null ? '正在下载更新 (${(pct * 100).toStringAsFixed(0)}%)' : '正在下载更新...';
        buttonLabel = '查看进度';
      case AppUpdateStatus.readyToInstall:
        statusLabel = '新版本 v${updateState.release?.version ?? ''} 已下载就绪';
        buttonLabel = '立即安装';
      case AppUpdateStatus.installing:
        statusLabel = '正在启动安装程序...';
        buttonLabel = '安装中';
      case AppUpdateStatus.error:
        statusLabel = '更新检查失败，可重试';
        buttonLabel = '重试检查';
      case AppUpdateStatus.idle:
        statusLabel = '检查更新${currentVersionText.isNotEmpty ? ' ($currentVersionText)' : ''}';
        buttonLabel = '检查更新';
    }

    return _SettingsSection(
      title: '软件更新',
      children: [
        _BooleanEntry(
          label: '自动更新',
          description: '开启后将在启动时自动检测并下载最新版本；关闭后仅在手动检查时更新',
          value: updateState.autoUpdateEnabled,
          onChanged: (value) async {
            await updateNotifier.setAutoUpdateEnabled(value);
          },
        ),
        _ButtonEntry(
          label: statusLabel,
          buttonLabel: buttonLabel,
          onTap: () async {
            if (updateState.status == AppUpdateStatus.checking ||
                updateState.status == AppUpdateStatus.installing) {
              return;
            }
            if (updateState.status == AppUpdateStatus.available ||
                updateState.status == AppUpdateStatus.downloading ||
                updateState.status == AppUpdateStatus.readyToInstall) {
              await UpdateDialog.open(context);
              return;
            }
            final release = await updateNotifier.checkForUpdates(manual: true);
            if (!context.mounted) return;
            if (release != null) {
              await UpdateDialog.open(context);
            } else {
              final latestState = context.ref.read(appUpdateProvider);
              final msg = latestState.status == AppUpdateStatus.error
                  ? (latestState.errorMessage ?? '检查更新失败')
                  : '当前已是最新版本';
              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(content: Text(msg)),
              );
            }
          },
        ),
      ],
    );
  }
}

extension on ThemeMode {
  String get humanName {
    switch (this) {
      case ThemeMode.system:
        return t.settingsTab.general.brightnessOptions.system;
      case ThemeMode.light:
        return t.settingsTab.general.brightnessOptions.light;
      case ThemeMode.dark:
        return t.settingsTab.general.brightnessOptions.dark;
    }
  }
}

extension on ColorMode {
  String get humanName {
    return switch (this) {
      ColorMode.system => t.settingsTab.general.colorOptions.system,
      ColorMode.localsend => t.appName,
      ColorMode.oled => t.settingsTab.general.colorOptions.oled,
      ColorMode.yaru => 'Yaru',
      ColorMode.custom => t.settingsTab.general.colorOptions.custom,
    };
  }
}
