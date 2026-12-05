import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'kugou_api_client.dart';
import 'kugou_auth.dart';

/// 概念版「听歌/看广告领 VIP」的每日自动领取。
///
/// 领到的是概念版会员，但取址接口按账号发地址，所以领完会员曲的 20018 会消失。
/// 每天只需跑一次，失败不重试（避免启动时连环打接口被风控），下次启动再试。
class KugouVipClaimer {
  KugouVipClaimer._();

  static final KugouVipClaimer instance = KugouVipClaimer._();

  static const String _prefsLastDay = 'kugou.vip.claim.day';
  static const String _prefsLastVipType = 'kugou.vip.claim.vipType';

  bool _running = false;

  /// 今天是不是已经领过了。
  Future<bool> claimedToday() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      return prefs.getString(_prefsLastDay) == _today();
    } catch (_) {
      return false;
    }
  }

  /// 启动时调用：没登录、今天领过、或正在跑就直接返回。
  ///
  /// 内部全部走后台，不阻塞启动。
  Future<void> runIfDue() async {
    if (_running) return;
    await KugouAuth.instance.ensureLoaded();
    final loggedIn = KugouAuth.instance.isLoggedIn.value;
    final done = loggedIn && await claimedToday();
    debugPrint('[KugouVip] 检查今日领取：已登录=$loggedIn，今日已领=$done');
    if (!loggedIn || done) return;
    _running = true;
    try {
      await _claim();
    } catch (e) {
      // 这里必须自己兜住：调用方是 unawaited，异常冒出去只会被 Zone 静默
      // 丢掉，日志里连个字都不会有（第一版就是这样，完全看不出有没有跑）。
      debugPrint('[KugouVip] 领取流程异常：$e');
    } finally {
      _running = false;
    }
  }

  /// 手动触发一次（设置页面的「立即领取」按钮用）。
  Future<int> claimNow() async {
    await KugouAuth.instance.ensureLoaded();
    if (!KugouAuth.instance.isLoggedIn.value) return 0;
    return _claim();
  }

  /// 返回领取后的会员类型；0 表示仍然不是会员。
  Future<int> _claim() async {
    final client = KugouApiClient.instance;
    var any = false;

    // ⓪ 没有 dfid 时会员曲一律取不到（日志里的 `data: []` 是酷狗按 IP 限流，
    //    过一会儿就好），先补一发；补不上也继续领，领按账号走。
    if (!KugouAuth.instance.hasDfid) {
      debugPrint('[KugouVip] dfid 缺失，先补注册一次');
      await client.retryDfidIfMissing();
    }

    // ① 看广告领（每天一次）
    if (await client.reportConceptAdPlay()) any = true;

    // ② 听歌领（活动允许领多天，逐天试，领到失败为止）
    for (var day = 0; day < 3; day++) {
      if (!await client.receiveConceptListenVip(receiveDay: day)) break;
      any = true;
    }

    // ③ 回读会员详情，把 vipType 写回本地（不刷新就不会生效）
    final vipType = await client.refreshVipType();
    debugPrint('[KugouVip] 今日领取完成：成功=$any，vipType=$vipType');
    await _markDone(vipType);
    return vipType;
  }

  Future<void> _markDone(int vipType) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_prefsLastDay, _today());
      await prefs.setInt(_prefsLastVipType, vipType);
    } catch (e) {
      debugPrint('[KugouVip] 记录领取日期失败：$e');
    }
  }

  /// 上次领到的会员类型，设置页展示用。
  Future<int> lastVipType() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      return prefs.getInt(_prefsLastVipType) ?? 0;
    } catch (_) {
      return 0;
    }
  }

  static String _today() {
    final now = DateTime.now();
    return '${now.year}-${now.month.toString().padLeft(2, '0')}-'
        '${now.day.toString().padLeft(2, '0')}';
  }
}
