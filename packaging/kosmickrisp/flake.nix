# x86_64 (Intel) build of Mesa's KosmicKrisp Vulkan driver plus the Khronos Vulkan loader, for Highball's Wine.
# Why: Highball's Wine is an Intel program running under Rosetta, so it only loads x86_64 libraries, and
# Homebrew no longer ships Intel macOS builds. nixpkgs 26.05 is the last release that supports x86_64-darwin.
# Why targeted overrides (no global overlay): changing zlib/libxml2 globally would rebuild LLVM for hours.
# Mesa, the Vulkan SDK pieces and zlib are bumped; LLVM/Clang, meson, python and the macOS SDK stay at 26.05.
# [Claude Sonnet 5.5, 2026-12-12]
{
  description = "x86_64 KosmicKrisp Vulkan driver + Vulkan loader for Rosetta-ish";

  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixpkgs-26.05-darwin";

  outputs = { self, nixpkgs }:
    let
      # Evaluated for Intel macOS only; building runs under Rosetta (extra-platforms = x86_64-darwin).
      system = "x86_64-darwin";
      pkgs = nixpkgs.legacyPackages.${system};
      lib = pkgs.lib;

      sdkVersion = "1.4.363.0";
      sdkTag = "vulkan-sdk-${sdkVersion}";

      # Khronos SDK source for one repo at the SDK tag; hash is the NAR hash of the unpacked tree.
      khronos = repo: hash: pkgs.fetchFromGitHub {
        owner = "KhronosGroup";
        inherit repo hash;
        rev = sdkTag;
      };

      # SPIRV-Headers: the 26.05 package backports a patch that the newer tag already contains, so drop it.
      spirv-headers = pkgs.spirv-headers.overrideAttrs (_: {
        version = sdkVersion;
        src = khronos "SPIRV-Headers" "sha256-PTD3GxQnENDngl6bf9YCmCVmvRgdBZczBosFCOCYEXU=";
        patches = [ ];
      });

      spirv-tools = (pkgs.spirv-tools.override { inherit spirv-headers; }).overrideAttrs (_: {
        version = sdkVersion;
        src = khronos "SPIRV-Tools" "sha256-EYMtZe3gcskWKgJ1VTS89poc/RyuzmcnJiOys5qfrwU=";
      });

      glslang = (pkgs.glslang.override { inherit spirv-headers spirv-tools; }).overrideAttrs (_: {
        version = sdkVersion;
        # glslang tags its SDK builds with the same vulkan-sdk tag, so reuse the Khronos source helper.
        src = khronos "glslang" "sha256-Dg51nelPWj19Ug1Eo2NFerDoSxEB0mo8VWsRWkNgcn8=";
        # The 26.05 external-gtest patch is already part of this glslang ("reversed patch" error), so drop it.
        patches = [ ];
      });

      vulkan-headers = pkgs.vulkan-headers.overrideAttrs (_: {
        version = sdkVersion;
        src = khronos "Vulkan-Headers" "sha256-E/SBlMW1oUeUT0MtWzQp0k+OSZLc9ho7g+1oTd7z7+Y=";
      });

      # The nixpkgs loader points SYSCONFDIR at MoltenVK's share dir; that would pull MoltenVK in for nothing
      # (we ship our own ICD json and set VK_DRIVER_FILES), so replace the flag and pass a null moltenvk.
      vulkan-loader = (pkgs.vulkan-loader.override { inherit vulkan-headers; moltenvk = { outPath = "/nonexistent"; }; })
        .overrideAttrs (old: {
          version = sdkVersion;
          src = khronos "Vulkan-Loader" "sha256-hm+e1rynOMa9uBGSzmxaYgzR32ZhWV9VC2q961UoCKo=";
          cmakeFlags = builtins.filter (f: !(lib.hasPrefix "-DSYSCONFDIR=" f)) old.cmakeFlags
            ++ [ "-DSYSCONFDIR=/etc" ];
        });

      # zlib 1.4 is used by Mesa only.
      zlib = pkgs.zlib.overrideAttrs (_: {
        version = "1.4";
        # nixpkgs' export-variable.patch is already in zlib 1.4 ("reversed patch" error), so drop it.
        patches = [ ];
        src = pkgs.fetchurl {
          url = "https://github.com/madler/zlib/releases/download/v1.4/zlib-1.4.tar.gz";
          hash = "sha256-At0Vl4NnenScBK290CtVuKK8x+BU9Rt2tUkZmpFq1YQ=";
        };
      });

      mesaVersion = "26.3.2";
      mesa = (pkgs.mesa.override {
        inherit glslang spirv-tools zlib;
        vulkanDrivers = [ "kosmickrisp" ];
        # No layers: the 26.05 default list names anti-lag, which Mesa 26.3 no longer accepts, and we only ship the driver.
        vulkanLayers = [ ];
      }).overrideAttrs (old: {
        version = mesaVersion;
        src = pkgs.fetchFromGitLab {
          domain = "gitlab.freedesktop.org";
          owner = "mesa";
          repo = "mesa";
          rev = "mesa-${mesaVersion}";
          hash = "sha256-wPsP2RYGE27TbdrGFUAe6C8FUXP3L3uw7Qp4BEOzpCI=";
        };
        patches = old.patches;
      });
    in
    {
      packages.${system} = {
        inherit mesa vulkan-loader spirv-headers spirv-tools glslang vulkan-headers zlib;
        default = mesa;
      };
    };
}
