// use it from root folder:
// `swift run --package-path xcfs build [all, awk, tar, ios_system, ...]`

import FMake
import class Foundation.ProcessInfo

// OutputLevel.default = .error
OutputLevel.default = .debug

// TODO: We can add more platforms here
let platforms: [Platform] = [.iPhoneOS, .iPhoneSimulator, .Catalyst]

let allSchemes = [
    "ios_system",
    "openssl_cli",
    "dash",
    "awk",
    "curl_ios", 
    "files",
    "shell",
    "ssh_cmd",
    "ssh_cmdA",
    "ssh_agent",
    "sshd",
    "tar",
    "text",
    ]
let dashSchemes = ["dash", "dashA", "dashB", "dashC", "dashD", "dashE"]

let args = ProcessInfo.processInfo.arguments 

var schemes: [String] 
if args.count > 1 && args[1] != "all" {
    schemes = args[1].components(separatedBy: ",")
} else {
    schemes = allSchemes 
}

var checksums: [[String?]] = []

for scheme in schemes {
    if scheme == "openssl_cli" {
        try sh("bash scripts/build_openssl_cli.sh")
    } else if scheme == "dash" {
        try sh("bash scripts/build_dash.sh")
        for dashScheme in dashSchemes {
            try cd(".build") {
                let zip = "\(dashScheme).xcframework.zip"
                try sh("zip --symlinks -r \(zip) \(dashScheme).xcframework")
                let chksum = try sha(path: zip)
                checksums.append([zip, chksum])
                try sh("rm -rf \(dashScheme)")
                try sh("mkdir \(dashScheme)")
                try sh("mv \(dashScheme).xcframework \(dashScheme)")
            }
        }
        continue
    } else {
        try xcxcf(
            dirPath: ".build",
            project: "ios_system",
            scheme: scheme,
            platforms: platforms.map { ($0, excludedArchs: []) }
        )
    }

    try cd(".build") {
        let zip = "\(scheme).xcframework.zip"
        try sh("zip --symlinks -r \(zip) \(scheme).xcframework")
        let chksum = try sha(path: zip)
        checksums.append([zip, chksum])
        try sh("rm -rf \(scheme)")
        try sh("mkdir \(scheme)")
        try sh("mv \(scheme).xcframework \(scheme)")
    }
}

var releaseNotes =
"""
Release notes:

\( checksums.markdown(headers: "File", "SHA 256") )

"""

try write(content: releaseNotes, atPath: ".build/release.md")
