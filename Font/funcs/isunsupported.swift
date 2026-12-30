//
//  isunsupported.swift
//  Font
//
//  Created by ruter on 30.03.26.
//

import UIKit
import Darwin

func devicemachine() -> String {
    var sysinfo = utsname()
    uname(&sysinfo)

    let mirror = Mirror(reflecting: sysinfo.machine)
    return mirror.children.reduce("") { identifier, element in
        guard let value = element.value as? Int8, value != 0 else { return identifier }
        return identifier + String(UnicodeScalar(UInt8(value)))
    }
}

func devicemarketingname() -> String {
    let names: [String: String] = [
        // iPhone 13
        "iPhone14,4": "iPhone 13 mini",
        "iPhone14,5": "iPhone 13",
        "iPhone14,2": "iPhone 13 Pro",
        "iPhone14,3": "iPhone 13 Pro Max",
        // iPhone 14
        "iPhone14,7": "iPhone 14",
        "iPhone14,8": "iPhone 14 Plus",
        "iPhone15,2": "iPhone 14 Pro",
        "iPhone15,3": "iPhone 14 Pro Max",
        // iPhone 15
        "iPhone15,4": "iPhone 15",
        "iPhone15,5": "iPhone 15 Plus",
        "iPhone16,1": "iPhone 15 Pro",
        "iPhone16,2": "iPhone 15 Pro Max",
        // iPhone 16
        "iPhone17,3": "iPhone 16",
        "iPhone17,4": "iPhone 16 Plus",
        "iPhone17,1": "iPhone 16 Pro",
        "iPhone17,2": "iPhone 16 Pro Max",
        "iPhone17,5": "iPhone 16e",
        // iPhone 17
        "iPhone18,3": "iPhone 17",
        "iPhone18,4": "iPhone 17 Air",
        "iPhone18,1": "iPhone 17 Pro",
        "iPhone18,2": "iPhone 17 Pro Max",
        // iPhone 18 Pro 系列
        "iPhone19,2": "iPhone 18 Pro",
        "iPhone19,3": "iPhone 18 Pro Max",
        "iPhone19,7": "iPhone 18 Pro Max",
        // iPhone Duo
        "iPhone19,4": "iPhone Duo",
    ]
    let machine = devicemachine()
    return names[machine] ?? machine
}

/// 旧版 DarkSword 路径的 MIE 限制（iPhone 18,x / A19 系列）。
/// 仅用于 iOS 16 – 26.0.1；iOS 27 的 ANE F2 路径改由已签名 offsets profile
/// 按 设备型号 + build 判定，profile 已覆盖 wide-VA 的 H18 设备，因此不套用此限制。
func hasmie() -> Bool {
    let machine = devicemachine()
    
    if machine.contains("iPhone18,") {
        return true
    }
    
    return false
}

func exceedsIOS18Limit(_ version: OperatingSystemVersion) -> Bool {
    version.majorVersion == 18 && (version.minorVersion, version.patchVersion) > (7, 1)
}

/// 当前设备 / 系统是否不在支持范围。
///
/// 支持范围（详见 docs/SUPPORTED_SYSTEMS.md）：
/// ┌──────────────────────┬──────────────────────────────────────────────┐
/// │ 系统版本             │ 内核读写后端                                 │
/// ├──────────────────────┼──────────────────────────────────────────────┤
/// │ iOS 16.0 – 26.0.1    │ iOS 18 系列最高支持 18.7.1                  │
/// │ iOS 27.0 – 27.2.1    │ 新增 ANE F2 路径（lara-f2，已签名 offsets）   │
/// │ iOS 27.3 及以后      │ 不支持（没有可用的 KASLR slide leak）        │
/// └──────────────────────┴──────────────────────────────────────────────┘
func isunsupported() -> Bool {
    let v = ProcessInfo.processInfo.operatingSystemVersion
    
    if v.majorVersion < 16 || exceedsIOS18Limit(v) {
        return true
    }
    
    if v.majorVersion >= 27 {
        // iOS 27.0 – 27.2.1：lara-f2 的 ANE F2 后端。
        // 是否真正可跑由 lara_profile_ready()（设备型号 + build 的已签名
        // profile）在激活时再次确认；这里只做版本范围门禁。
        // 27 路径不再套用 hasmie()（profile 覆盖 wide-VA / H18 设备）。
        if !isANEF2Version(v) {
            return true
        }
        if isdebugged() {
            return true
        }
        return false
    }
    
    if v.majorVersion > 26 {
        return true
    }
    
    if v.majorVersion == 26 {
        if v.minorVersion > 0 { return true }
        if v.minorVersion == 0 && v.patchVersion > 1 { return true }
    }
    
    if hasmie() {
        return true
    }
    
    if isdebugged() {
        return true
    }
    
    return false
}
