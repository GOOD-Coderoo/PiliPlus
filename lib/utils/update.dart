import 'dart:io' show Platform;

import 'package:PiliPlus/build_config.dart';
import 'package:PiliPlus/common/constants.dart';
import 'package:PiliPlus/http/api.dart';
import 'package:PiliPlus/http/browser_ua.dart';
import 'package:PiliPlus/http/init.dart';
import 'package:PiliPlus/utils/accounts/account.dart';
import 'package:PiliPlus/utils/page_utils.dart';
import 'package:PiliPlus/utils/storage.dart';
import 'package:PiliPlus/utils/storage_key.dart';
import 'package:device_info_plus/device_info_plus.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show kDebugMode;
import 'package:flutter_smart_dialog/flutter_smart_dialog.dart';
import 'package:material_ui/material_ui.dart';

abstract final class Update {
  // 检查更新
  static Future<void> checkUpdate([bool isAuto = true]) async {
    if (kDebugMode) return;
    SmartDialog.dismiss();
    try {
      final res = await Request().get(
        Api.latestApp,
        options: Options(
          headers: {'user-agent': BrowserUa.mob},
          extra: {'account': const NoAccount()},
        ),
      );
      if (res.data is Map || res.data.isEmpty) {
        if (!isAuto) {
          SmartDialog.showToast('检查更新失败，GitHub接口未返回数据，请检查网络');
        }
        return;
      }
      final data = res.data[0];

      // 判断是否需要更新。
      //
      // 原先只看时间：BuildConfig.buildTime >= release.created_at 就认为已是最新。
      // 但 release 的 created_at 是构建结束后才生成的，必然晚于构建时写入的
      // buildTime，于是刚装上新包仍会被提示「发现新版本」，点下载还是同一个包。
      //
      // 改为优先比较版本号：release 的 tag_name 与本机 versionName 相同即视为最新。
      // 只有在版本号无法比较时，才退回按时间判断。
      final String latestTag = '${data['tag_name'] ?? ''}'.trim();
      final String currentVer = BuildConfig.versionName.trim();
      final bool? newerByVersion = _isNewerVersion(latestTag, currentVer);
      final int latest =
          DateTime.parse(data['created_at']).millisecondsSinceEpoch ~/ 1000;

      final bool upToDate = newerByVersion != null
          ? !newerByVersion
          : BuildConfig.buildTime >= latest;

      if (upToDate) {
        if (!isAuto) {
          SmartDialog.showToast('已是最新版本');
        }
      } else {
        SmartDialog.show(
          animationType: SmartAnimationType.centerFade_otherSlide,
          builder: (context) {
            final colorScheme = ColorScheme.of(context);
            Widget downloadBtn(String text, {String? ext}) => TextButton(
              onPressed: () => onDownload(data, ext: ext),
              child: Text(text),
            );
            return AlertDialog(
              title: const Text('🎉 发现新版本 '),
              content: SizedBox(
                height: 280,
                child: SingleChildScrollView(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '${data['tag_name']}',
                        style: const TextStyle(fontSize: 20),
                      ),
                      const SizedBox(height: 8),
                      Text('${data['body']}'),
                      TextButton(
                        onPressed: () => PageUtils.launchURL(
                          '${Constants.sourceCodeUrl}/commits/main',
                        ),
                        child: Text(
                          "点此查看完整更新(即commit)内容",
                          style: TextStyle(color: colorScheme.primary),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              actions: [
                if (isAuto)
                  TextButton(
                    onPressed: () {
                      SmartDialog.dismiss();
                      GStorage.setting.put(SettingBoxKey.autoUpdate, false);
                    },
                    child: Text(
                      '不再提醒',
                      style: TextStyle(color: colorScheme.outline),
                    ),
                  ),
                TextButton(
                  onPressed: SmartDialog.dismiss,
                  child: Text(
                    '取消',
                    style: TextStyle(color: colorScheme.outline),
                  ),
                ),
                if (Platform.isWindows) ...[
                  downloadBtn('zip', ext: 'zip'),
                  downloadBtn('exe', ext: 'exe'),
                ] else if (Platform.isLinux) ...[
                  downloadBtn('rpm', ext: 'rpm'),
                  downloadBtn('deb', ext: 'deb'),
                  downloadBtn('targz', ext: 'tar.gz'),
                ] else
                  downloadBtn('Github'),
              ],
            );
          },
        );
      }
    } catch (e) {
      if (kDebugMode) debugPrint('failed to check update: $e');
    }
  }

  // 比较版本号，返回 release 是否比本机新。
  //
  // 本机 versionName 在 Android 上形如 2.2.1-30915e46c，release 的 tag 形如 2.2.1，
  // 因此只取数字段（x.y.z）逐段比较，忽略 -commitHash 这类后缀。
  // 版本号必须以数字开头（允许 v 前缀），像 release23 这类非版本 tag 不参与比较，
  // 返回 null，由调用方退回按时间判断。
  static bool? _isNewerVersion(String latest, String current) {
    final RegExp re = RegExp(r'^[vV]?(\d+(?:\.\d+)*)$');
    // 去掉 -xxx 后缀再匹配，例如 2.2.1-30915e46c -> 2.2.1
    final String lClean = latest.split('-').first.trim();
    final String cClean = current.split('-').first.trim();
    final Match? lm = re.firstMatch(lClean);
    final Match? cm = re.firstMatch(cClean);
    if (lm == null || cm == null) return null;

    List<int> parse(String s) =>
        s.split('.').map((e) => int.tryParse(e) ?? 0).toList();

    final List<int> l = parse(lm.group(1)!);
    final List<int> c = parse(cm.group(1)!);
    final int len = l.length > c.length ? l.length : c.length;
    for (int i = 0; i < len; i++) {
      final int lv = i < l.length ? l[i] : 0;
      final int cv = i < c.length ? c[i] : 0;
      if (lv != cv) return lv > cv;
    }
    return false; // 版本号相同：不是新版本
  }

  // 下载适用于当前系统的安装包
  static Future<void> onDownload(Map data, {String? ext}) async {
    SmartDialog.dismiss();
    try {
      void download(String plat) {
        if (data['assets'].isNotEmpty) {
          for (Map<String, dynamic> i in data['assets']) {
            final String name = i['name'];
            if (name.contains(plat) &&
                (ext == null || ext.isEmpty ? true : name.endsWith(ext))) {
              PageUtils.launchURL(i['browser_download_url']);
              return;
            }
          }
          throw UnsupportedError('platform not found: $plat');
        }
      }

      if (Platform.isAndroid) {
        // 获取设备信息
        AndroidDeviceInfo androidInfo = await DeviceInfoPlugin().androidInfo;
        // [arm64-v8a]
        download(androidInfo.supportedAbis.first);
      } else {
        download(Platform.operatingSystem);
      }
    } catch (e) {
      if (kDebugMode) debugPrint('download error: $e');
      PageUtils.launchURL('${Constants.sourceCodeUrl}/releases/latest');
    }
  }
}
