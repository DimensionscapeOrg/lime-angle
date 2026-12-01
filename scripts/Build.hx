import haxe.Json;
import haxe.SysTools;
import haxe.crypto.Sha256;
import haxe.io.Path;
import sys.FileSystem;
import sys.io.File;
import sys.io.Process;

using StringTools;

/**
	Builds ANGLE's libEGL and libGLESv2 at the commit in `ANGLE_COMMIT`, and puts
	builds together as this haxelib holds them. Run it from the repository's root:

	    haxe -cp scripts --run Build windows x64 [-workdir dir] [-outdir dir] [-installsdk]
	    haxe -cp scripts --run Build package dir... [-outdir dir]

	A build is for one target, `windows x64`, `windows x86`, `mac arm64` or
	`mac x64`, and runs on a host of that platform. It writes the libraries to
	`ndll/<folder>/` in its output folder, ANGLE's headers to `include/`, and the
	licenses of what the libraries are built with to `licenses/<folder>.json`.
	depot_tools and ANGLE's checkout go in the work folder, `angle-build` by
	default, which takes several gigabytes.

	`package` copies the libraries and headers of one or more builds into its
	output folder, the repository's root by default, and writes a `LICENSE.md`
	that covers all of them.

	Windows builds need Git, Python 3, Visual Studio 2022 or later, and the Windows
	SDK that Chromium's build at that commit names, which `-installsdk` installs.
	macOS builds need Git, Python 3 and Xcode with the macOS 15 SDK or later.
**/
class Build
{
	static var targets:Array<Target> = [
		{
			platform: "windows",
			arch: "x64",
			folder: "Windows64",
			name: "Windows",
			backEnd: "Direct3D 11",
			libraries: ["libEGL.dll", "libGLESv2.dll"],
			args: ["angle_enable_d3d9 = false", "angle_enable_d3d11 = true"]
		},
		{
			platform: "windows",
			arch: "x86",
			folder: "Windows",
			name: "Windows",
			backEnd: "Direct3D 11",
			libraries: ["libEGL.dll", "libGLESv2.dll"],
			args: ["angle_enable_d3d9 = false", "angle_enable_d3d11 = true"]
		},
		{
			platform: "mac",
			arch: "arm64",
			folder: "MacArm64",
			name: "macOS",
			backEnd: "Metal",
			libraries: ["libEGL.dylib", "libGLESv2.dylib"],
			args: ["angle_enable_metal = true"]
		},
		{
			platform: "mac",
			arch: "x64",
			folder: "Mac64",
			name: "macOS",
			backEnd: "Metal",
			libraries: ["libEGL.dylib", "libGLESv2.dylib"],
			args: ["angle_enable_metal = true"]
		}
	];

	// Every other back end is off, as are test suites and tracing
	static var commonArgs = [
		"is_debug = false",
		"is_component_build = false",
		"symbol_level = 0",
		"use_siso = false",
		"angle_build_all = false",
		"angle_has_frame_capture = false",
		"angle_enable_gl = false",
		"angle_enable_null = false",
		"angle_enable_vulkan = false",
		"angle_enable_wgpu = false"
	];

	// Test suites, tracing tools and the back ends left out take most of the
	// checkout, and none of them are built
	static var unusedDeps = [
		"third_party/catapult",
		"third_party/dawn",
		"third_party/llvm/src",
		"third_party/SwiftShader",
		"third_party/VK-GL-CTS/src"
	];

	static var headerFolders = ["EGL", "GLES2", "GLES3", "KHR"];

	// Microsoft's installer for each Windows SDK that Chromium's build has named,
	// as the winget manifest for it gives them
	static var sdkInstallers:Map<String, {url:String, sha256:String}> = [
		"10.0.28000.0" => {
			url: "https://download.microsoft.com/download/e6cfffdc-0d3e-4c6c-96d7-d491da459a07/KIT_BUNDLE_WINDOWSSDK_MEDIACREATION/winsdksetup.exe",
			sha256: "E8E264ACA8BC34ABDF592352BF09F986A85CDB96DB0EFBA405CA9E149181FE61"
		}
	];

	static var root:String;

	public static function main():Void
	{
		root = Path.removeTrailingSlashes(Sys.getCwd());
		if (!FileSystem.exists(Path.join([root, "ANGLE_COMMIT"])))
		{
			fail("Run this from the root of the lime-angle repository");
		}

		var words = [];
		var workDir = Path.join([root, "angle-build"]);
		var outDir = null;
		var installSdk = false;

		var args = Sys.args();
		var i = 0;
		while (i < args.length)
		{
			switch (args[i])
			{
				case "-workdir" if (i + 1 < args.length):
					workDir = args[++i];
				case "-outdir" if (i + 1 < args.length):
					outDir = args[++i];
				case "-installsdk":
					installSdk = true;
				case arg if (arg.startsWith("-")):
					fail("Unknown option " + arg + "\n" + usage());
				case arg:
					words.push(arg);
			}
			i++;
		}

		if (words.length > 0 && words[0] == "package")
		{
			packageBuilds(words.slice(1), outDir != null ? outDir : root);
		}
		else if (words.length == 2)
		{
			var target = null;
			for (candidate in targets)
			{
				if (candidate.platform == words[0] && candidate.arch == words[1]) target = candidate;
			}
			if (target == null)
			{
				fail("There is no " + words.join(" ") + " build\n" + usage());
			}
			build(target, workDir, outDir != null ? outDir : Path.join([workDir, "lime-angle-" + target.folder]), installSdk);
		}
		else
		{
			fail(usage());
		}
	}

	static function usage():String
	{
		var names = [for (target in targets) target.platform + " " + target.arch];
		return "Usage:\n"
			+ "  haxe -cp scripts --run Build <target> [-workdir dir] [-outdir dir] [-installsdk]\n"
			+ "  haxe -cp scripts --run Build package <build dir>... [-outdir dir]\n"
			+ "Targets: " + names.join(", ");
	}

	static function build(target:Target, workDir:String, outDir:String, installSdk:Bool):Void
	{
		var host = Sys.systemName();
		if ((target.platform == "windows" && host != "Windows") || (target.platform == "mac" && host != "Mac"))
		{
			fail("A " + target.name + " build runs on " + target.name);
		}

		var commit = File.getContent(Path.join([root, "ANGLE_COMMIT"])).trim();
		FileSystem.createDirectory(workDir);
		FileSystem.createDirectory(outDir);
		workDir = FileSystem.absolutePath(workDir);
		outDir = FileSystem.absolutePath(outDir);

		// depot_tools sets itself up the first time gclient runs. On Windows, with
		// DEPOT_TOOLS_WIN_TOOLCHAIN=0, the build uses the Visual Studio that is
		// installed, not Google's own packaged toolchain.
		var depotTools = Path.join([workDir, "depot_tools"]);
		if (!FileSystem.exists(Path.join([depotTools, ".git"])))
		{
			run("git", ["clone", "--depth", "1", "https://chromium.googlesource.com/chromium/tools/depot_tools.git", depotTools]);
		}
		var separator = host == "Windows" ? ";" : ":";
		Sys.putEnv("PATH", depotTools + separator + Sys.getEnv("PATH"));
		if (host == "Windows")
		{
			Sys.putEnv("DEPOT_TOOLS_WIN_TOOLCHAIN", "0");
		}

		// The first run fetches depot_tools' own Python on Windows, which python3
		// below is. gclient with no command prints its help, and its exit code
		// says nothing about that.
		Sys.command("gclient");
		run("python3", ["--version"]);

		var angle = Path.join([workDir, "angle"]);
		if (!FileSystem.exists(Path.join([angle, ".git"])))
		{
			run("git", ["init", angle]);
			run("git", ["-C", angle, "remote", "add", "origin", "https://chromium.googlesource.com/angle/angle.git"]);
		}
		run("git", ["-C", angle, "fetch", "--depth", "1", "origin", commit]);
		run("git", ["-C", angle, "checkout", "--force", "FETCH_HEAD"]);

		Sys.setCwd(angle);
		if (!FileSystem.exists(".gclient"))
		{
			run("python3", ["scripts/bootstrap.py"]);
		}
		stripDeps("DEPS", unusedDeps);
		run("gclient", ["sync", "--no-history", "--jobs", "8"]);

		if (target.platform == "windows")
		{
			installWindowsSdk(workDir, installSdk);
		}

		var out = "out/" + target.folder;
		FileSystem.createDirectory(out);
		var gnArgs = ['target_cpu = "' + target.arch + '"'].concat(commonArgs).concat(target.args);
		File.saveContent(out + "/args.gn", gnArgs.join("\n") + "\n");

		run("gn", ["gen", out]);
		run("autoninja", ["-C", out, "libEGL", "libGLESv2"]);

		var dest = Path.join([outDir, "ndll", target.folder]);
		deleteDirectory(dest);
		FileSystem.createDirectory(dest);
		for (library in target.libraries)
		{
			File.copy(Path.join([out, library]), Path.join([dest, library]));
		}

		for (folder in headerFolders)
		{
			var headers = Path.join([outDir, "include", folder]);
			deleteDirectory(headers);
			FileSystem.createDirectory(headers);
			for (file in FileSystem.readDirectory("include/" + folder))
			{
				if (file.endsWith(".h")) File.copy("include/" + folder + "/" + file, Path.join([headers, file]));
			}
		}

		writeLicenses(out, target, commit, Path.join([outDir, "licenses", target.folder + ".json"]));

		if (target.platform == "windows")
		{
			checkWindowsLibraries(target, dest);
		}
		else
		{
			checkMacLibraries(target, dest);
		}
	}

	/**
		Chromium's build needs the exact Windows SDK it names, as it targets a
		Windows version that older SDK headers leave parts of their API out for
	**/
	static function installWindowsSdk(workDir:String, install:Bool):Void
	{
		var version = ~/SDK_VERSION = '([0-9.]+)'/;
		if (!version.match(File.getContent("build/toolchain/win/setup_toolchain.py")))
		{
			fail("build/toolchain/win/setup_toolchain.py names no SDK_VERSION");
		}
		var sdk = version.matched(1);

		var header = Path.join([Sys.getEnv("ProgramFiles(x86)"), "Windows Kits", "10", "Include", sdk, "um", "windows.h"]);
		if (FileSystem.exists(header)) return;

		var installer = sdkInstallers.get(sdk);
		if (!install)
		{
			fail("Chromium's build needs Windows SDK " + sdk + ". Install it with its C++ headers and libraries, or build with -installsdk.");
		}
		if (installer == null)
		{
			fail("There is no installer here for Windows SDK " + sdk + ". Add the one its winget manifest (Microsoft.WindowsSDK."
				+ ~/\.0$/.replace(sdk, "") + ") gives.");
		}

		log("Installing Windows SDK " + sdk);
		var setup = Path.join([workDir, "winsdksetup.exe"]);
		run("curl", ["--fail", "--location", "--silent", "--show-error", "--output", setup, installer.url]);
		var hash = Sha256.make(File.getBytes(setup)).toHex().toUpperCase();
		if (hash != installer.sha256)
		{
			fail("winsdksetup.exe for Windows SDK " + sdk + " has SHA-256 " + hash + ", not " + installer.sha256);
		}

		var logFile = Path.join([workDir, "winsdksetup.log"]);
		var code = Sys.command(setup, [
			"/features", "OptionId.DesktopCPPx64", "OptionId.DesktopCPPx86", "OptionId.WindowsDesktopDebuggers",
			"/quiet", "/norestart", "/log", logFile
		]);

		// 3010 asks for a restart, which the headers and libraries don't need
		if ((code != 0 && code != 3010) || !FileSystem.exists(header))
		{
			for (file in FileSystem.readDirectory(workDir))
			{
				if (file.startsWith("winsdksetup") && file.endsWith(".log"))
				{
					var lines = File.getContent(Path.join([workDir, file])).split("\n");
					log(lines.slice(Std.int(Math.max(0, lines.length - 40))).join("\n"));
				}
			}
			fail("Windows SDK " + sdk + " did not install (exit code " + code + ")");
		}
	}

	/**
		Removes entries from the deps of a gclient DEPS file, so gclient sync leaves
		those checkouts out. An entry runs from its quoted key to the comma that ends
		its value. A key that isn't there is reported and skipped.
	**/
	static function stripDeps(path:String, keys:Array<String>):Void
	{
		var text = File.getContent(path);

		for (key in keys)
		{
			var entry = new EReg("^[ \t]*['\"]" + EReg.escape(key) + "['\"][ \t]*:", "m");
			if (!entry.match(text))
			{
				log("not in DEPS, skipped " + key);
				continue;
			}

			var start = entry.matchedPos().pos;
			var end = entryEnd(text, start + entry.matchedPos().len);

			// Take the rest of the line the entry ends on, when only space is left on it
			var newline = text.indexOf("\n", end);
			if (newline != -1 && text.substring(end, newline).trim() == "")
			{
				end = newline + 1;
			}

			text = text.substring(0, start) + text.substring(end);
			log("removed " + key);
		}

		File.saveContent(path, text);
	}

	static function entryEnd(text:String, start:Int):Int
	{
		var depth = 0;
		var quote = null;
		var i = start;

		while (i < text.length)
		{
			var c = text.charAt(i);
			if (quote != null)
			{
				if (c == "\\")
				{
					i++;
				}
				else if (c == quote)
				{
					quote = null;
				}
			}
			else if (c == "'" || c == '"')
			{
				quote = c;
			}
			else if (c == "{" || c == "[" || c == "(")
			{
				depth++;
			}
			else if (c == "}" || c == "]" || c == ")")
			{
				if (depth == 0) return i;
				depth--;
			}
			else if (c == "," && depth == 0)
			{
				return i + 1;
			}
			i++;
		}

		fail("The DEPS entry at " + start + " never ends");
		return -1;
	}

	/**
		Writes the license of each third-party library that libEGL and libGLESv2
		are built from, as GN lists their dependencies, with ANGLE's own
	**/
	static function writeLicenses(out:String, target:Target, commit:String, path:String):Void
	{
		var roots = new Map<String, Bool>();
		for (library in ["//:libEGL", "//:libGLESv2"])
		{
			for (label in ~/\s+/g.split(capture("gn", ["desc", out, library, "deps", "--all"])))
			{
				label = label.split("(")[0];
				if (!label.startsWith("//")) continue;
				var libraryRoot = findLibraryRoot(label.substr(2).split(":")[0]);
				if (libraryRoot != null) roots.set(libraryRoot, true);
			}
		}

		var sorted = [for (libraryRoot in roots.keys()) libraryRoot];
		sorted.sort(function(a, b) return Reflect.compare(Path.withoutDirectory(a).toLowerCase(), Path.withoutDirectory(b).toLowerCase()));

		var libraries = [];
		var missing = [];
		for (libraryRoot in sorted)
		{
			var license = findLicense(libraryRoot);
			if (license == null)
			{
				missing.push(libraryRoot);
				continue;
			}
			log(Path.withoutDirectory(libraryRoot) + ": " + license);
			libraries.push({name: Path.withoutDirectory(libraryRoot), root: libraryRoot, text: readText(license)});
		}

		for (libraryRoot in missing)
		{
			log("error: no license file found in " + libraryRoot);
		}
		if (missing.length > 0)
		{
			fail("Some libraries ANGLE is built with have no license file here");
		}

		var licenses:Licenses = {
			commit: commit,
			platform: target.name,
			backEnd: target.backEnd,
			angle: readText("LICENSE"),
			libraries: libraries
		};

		FileSystem.createDirectory(Path.directory(path));
		File.saveContent(path, Json.stringify(licenses, null, "\t"));
	}

	// The library is the folder just below the last third_party in the path
	static function findLibraryRoot(directory:String):String
	{
		var parts = directory.split("/");
		var i = parts.length - 2;
		while (i >= 0)
		{
			if (parts[i] == "third_party") return parts.slice(0, i + 2).join("/");
			i--;
		}
		return null;
	}

	static function findLicense(libraryRoot:String):String
	{
		// A library under buildtools/ has its build files there and its source, with
		// the license, in third_party/<name>/src, as libc++ does
		var name = Path.withoutDirectory(libraryRoot);
		for (folder in [libraryRoot, libraryRoot + "/src", "third_party/" + name + "/src"])
		{
			for (file in ["LICENSE", "LICENSE.txt", "LICENSE.md", "COPYING", "NOTICE"])
			{
				var candidate = folder + "/" + file;
				if (FileSystem.exists(candidate) && !FileSystem.isDirectory(candidate)) return candidate;
			}
		}
		return null;
	}

	/**
		The libraries are used beside applications that may not have the Visual C++
		runtime installed, so they must link it statically
	**/
	static function checkWindowsLibraries(target:Target, dest:String):Void
	{
		var machine = target.arch == "x64" ? 0x8664 : 0x14C;
		var runtime = ~/vcruntime|msvcp|api-ms-win-crt/i;
		var failed = false;

		for (library in target.libraries)
		{
			var path = Path.join([dest, library]);
			var pe = readPortableExecutable(path);
			log(path + " imports:");
			for (name in pe.imports)
			{
				log("  " + name);
			}

			if (pe.machine != machine)
			{
				log("error: " + library + " is for machine 0x" + StringTools.hex(pe.machine) + ", not " + target.arch);
				failed = true;
			}

			var needed = pe.imports.filter(function(name) return runtime.match(name));
			if (needed.length > 0)
			{
				log("error: " + library + " needs the Visual C++ runtime: " + needed.join(", "));
				failed = true;
			}
		}

		if (failed) fail("The libraries can't be used as they are");
	}

	static function readPortableExecutable(path:String):{machine:Int, imports:Array<String>}
	{
		var data = File.getBytes(path);

		var pe = data.getInt32(0x3C);
		if (data.get(pe) != "P".code || data.get(pe + 1) != "E".code || data.get(pe + 2) != 0 || data.get(pe + 3) != 0)
		{
			fail(path + " is not a PE file");
		}

		var machine = data.getUInt16(pe + 4);
		var sections = data.getUInt16(pe + 6);
		var optionalSize = data.getUInt16(pe + 20);
		var optional = pe + 24;
		var directories = optional + (data.getUInt16(optional) == 0x20B ? 112 : 96);

		var sectionTable = [];
		for (i in 0...sections)
		{
			var section = optional + optionalSize + i * 40;
			var virtualSize = data.getInt32(section + 8);
			var rawSize = data.getInt32(section + 16);
			sectionTable.push({
				address: data.getInt32(section + 12),
				size: virtualSize > rawSize ? virtualSize : rawSize,
				pointer: data.getInt32(section + 20)
			});
		}

		function offset(rva:Int):Int
		{
			for (section in sectionTable)
			{
				if (rva >= section.address && rva < section.address + section.size) return rva - section.address + section.pointer;
			}
			fail("RVA 0x" + StringTools.hex(rva) + " is in no section of " + path);
			return -1;
		}

		function string(rva:Int):String
		{
			var start = offset(rva);
			var end = start;
			while (data.get(end) != 0)
			{
				end++;
			}
			return data.getString(start, end - start);
		}

		var imports = [];

		// Import descriptors are 20 bytes, with the name's RVA at 12, and end with an empty one
		var rva = data.getInt32(directories + 1 * 8);
		if (rva != 0)
		{
			var entry = offset(rva);
			while (data.getInt32(entry + 12) != 0)
			{
				imports.push(string(data.getInt32(entry + 12)));
				entry += 20;
			}
		}

		// Delay-load descriptors are 32 bytes, with the name's RVA at 4
		rva = data.getInt32(directories + 13 * 8);
		if (rva != 0)
		{
			var entry = offset(rva);
			while (data.getInt32(entry + 4) != 0)
			{
				imports.push(string(data.getInt32(entry + 4)) + " (delay-loaded)");
				entry += 32;
			}
		}

		return {machine: machine, imports: imports};
	}

	/**
		The libraries go into application bundles on Macs that have only macOS, so
		they must link nothing but the system's libraries and each other
	**/
	static function checkMacLibraries(target:Target, dest:String):Void
	{
		var arch = target.arch == "x64" ? "x86_64" : target.arch;
		var failed = false;

		for (library in target.libraries)
		{
			var path = Path.join([dest, library]);

			var archs = capture("lipo", ["-archs", path]).trim();
			if (archs != arch)
			{
				log("error: " + library + " is for " + archs + ", not " + arch);
				failed = true;
			}

			var minimum = ~/minos ([0-9.]+)/;
			if (minimum.match(capture("otool", ["-l", path])))
			{
				log(path + " needs macOS " + minimum.matched(1) + " or later");
			}

			// The first line names the file, and the first library after it is the
			// library's own install name
			log(path + " links:");
			var lines = capture("otool", ["-L", path]).split("\n");
			for (line in lines.slice(1))
			{
				var name = line.trim().split(" (")[0];
				if (name == "") continue;
				log("  " + name);

				var own = target.libraries.indexOf(Path.withoutDirectory(name)) > -1;
				if (!own && !name.startsWith("/System/Library/") && !name.startsWith("/usr/lib/"))
				{
					log("error: " + library + " links " + name + ", which isn't part of macOS");
					failed = true;
				}
			}
		}

		if (failed) fail("The libraries can't be used as they are");
	}

	/**
		Copies the libraries and headers of builds into `outDir`, and writes a
		`LICENSE.md` there that covers all of them
	**/
	static function packageBuilds(dirs:Array<String>, outDir:String):Void
	{
		if (dirs.length == 0)
		{
			fail("package needs the folders of one or more builds\n" + usage());
		}

		var commit = null;
		var angle = null;
		var platforms = [];
		var libraries = new Map<String, {name:String, root:String, text:String, platforms:Array<String>}>();

		for (dir in dirs)
		{
			var licensesDir = Path.join([dir, "licenses"]);
			if (!FileSystem.exists(licensesDir))
			{
				fail(dir + " is not the output of a build");
			}

			for (file in FileSystem.readDirectory(licensesDir))
			{
				var licenses:Licenses = Json.parse(File.getContent(Path.join([licensesDir, file])));
				if (commit != null && licenses.commit != commit)
				{
					fail("The builds are of different ANGLE commits, " + commit + " and " + licenses.commit);
				}
				commit = licenses.commit;
				angle = licenses.angle;

				var known = false;
				for (platform in platforms)
				{
					if (platform.name == licenses.platform) known = true;
				}
				if (!known) platforms.push({name: licenses.platform, backEnd: licenses.backEnd});

				for (library in licenses.libraries)
				{
					var entry = libraries.get(library.root);
					if (entry == null)
					{
						libraries.set(library.root, {name: library.name, root: library.root, text: library.text, platforms: [licenses.platform]});
					}
					else if (entry.platforms.indexOf(licenses.platform) == -1)
					{
						entry.platforms.push(licenses.platform);
					}
				}
			}

			var ndll = Path.join([dir, "ndll"]);
			for (folder in FileSystem.readDirectory(ndll))
			{
				copyDirectory(Path.join([ndll, folder]), Path.join([outDir, "ndll", folder]));
				log("ndll/" + folder + " from " + dir);
			}
		}

		// Each build has ANGLE's headers from the same commit
		for (folder in headerFolders)
		{
			copyDirectory(Path.join([dirs[0], "include", folder]), Path.join([outDir, "include", folder]));
		}

		// Windows before macOS, as the targets list them
		var order = [];
		for (target in targets)
		{
			if (order.indexOf(target.name) == -1) order.push(target.name);
		}
		platforms.sort(function(a, b) return order.indexOf(a.name) - order.indexOf(b.name));

		var builtFor = [for (platform in platforms) "for " + platform.name + " with its " + platform.backEnd + " back end"];
		var text = "Licenses\n"
			+ "========\n"
			+ "\n"
			+ "`libEGL` and `libGLESv2` are ANGLE at commit " + commit + ", built by this repository's `scripts/Build.hx`, "
			+ builtFor.join(" and ") + ". The headers in `include/` are ANGLE's own, unchanged. ANGLE's source, and the libraries "
			+ "it is built with at the revisions its `DEPS` names, are at https://chromium.googlesource.com/angle/angle.\n"
			+ "\n"
			+ "The scripts in `scripts/` and the workflow that runs them are under the MIT license, as Lime is.\n";

		text += section("ANGLE", "ANGLE is under a BSD license, below.", angle);

		var sorted = [for (entry in libraries) entry];
		sorted.sort(function(a, b) return Reflect.compare(a.name.toLowerCase(), b.name.toLowerCase()));
		for (entry in sorted)
		{
			var which = entry.platforms.length < platforms.length ? " for " + entry.platforms.join(" and ") : "";
			text += section(entry.name, "ANGLE's libraries" + which + " are built with " + entry.name + ", from `" + entry.root + "` in ANGLE's checkout.",
				entry.text);
		}

		File.saveContent(Path.join([outDir, "LICENSE.md"]), text);
		log("LICENSE.md with " + sorted.length + " libraries besides ANGLE");
	}

	static function section(title:String, line:String, license:String):String
	{
		var underline = "";
		for (i in 0...title.length)
		{
			underline += "-";
		}
		return "\n\n" + title + "\n" + underline + "\n\n" + line + "\n\n```\n" + license + "\n```\n";
	}

	// License files keep the line endings of the checkout, which are CRLF on Windows
	static function readText(path:String):String
	{
		var text = File.getContent(path).replace("\r\n", "\n");
		while (text.startsWith("\n"))
		{
			text = text.substr(1);
		}
		while (text.endsWith("\n"))
		{
			text = text.substr(0, text.length - 1);
		}
		return text;
	}

	static function copyDirectory(source:String, dest:String):Void
	{
		deleteDirectory(dest);
		FileSystem.createDirectory(dest);
		for (item in FileSystem.readDirectory(source))
		{
			var from = Path.join([source, item]);
			if (FileSystem.isDirectory(from))
			{
				copyDirectory(from, Path.join([dest, item]));
			}
			else
			{
				File.copy(from, Path.join([dest, item]));
			}
		}
	}

	// Only for folders this script writes, which hold no links
	static function deleteDirectory(path:String):Void
	{
		if (!FileSystem.exists(path)) return;
		for (item in FileSystem.readDirectory(path))
		{
			var child = Path.join([path, item]);
			if (FileSystem.isDirectory(child))
			{
				deleteDirectory(child);
			}
			else
			{
				FileSystem.deleteFile(child);
			}
		}
		FileSystem.deleteDirectory(path);
	}

	static function run(command:String, args:Array<String>):Void
	{
		log("> " + command + " " + args.join(" "));
		var code = Sys.command(command, args);
		if (code != 0)
		{
			fail(command + " " + args.join(" ") + " exited with " + code);
		}
	}

	// Runs a command through the shell, which finds depot_tools' .bat files on Windows, and gives its output
	static function capture(command:String, args:Array<String>):String
	{
		var line = [for (arg in [command].concat(args)) Sys.systemName() == "Windows" ? SysTools.quoteWinArg(arg, true) : SysTools.quoteUnixArg(arg)];
		var process = new Process(line.join(" "));
		var output = process.stdout.readAll().toString();
		var code = process.exitCode();
		process.close();
		if (code != 0)
		{
			fail(command + " " + args.join(" ") + " exited with " + code);
		}
		return output;
	}

	static function log(message:String):Void
	{
		Sys.println(message);
		Sys.stdout().flush();
	}

	static function fail(message:String):Void
	{
		log("error: " + message);
		Sys.exit(1);
	}
}

typedef Target =
{
	var platform:String;
	var arch:String;
	var folder:String;
	var name:String;
	var backEnd:String;
	var libraries:Array<String>;
	var args:Array<String>;
}

typedef Licenses =
{
	var commit:String;
	var platform:String;
	var backEnd:String;
	var angle:String;
	var libraries:Array<{name:String, root:String, text:String}>;
}
