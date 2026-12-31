{
  platforms = {
    aarch64-darwin = "osx_arm64";
    aarch64-linux = "linux_arm64";
    x86_64-linux = "linux_amd64";
  };

  hashes = {
    "1.4.3" = {
      aarch64-darwin = {
        fts = "sha256-B1ZqN6kvxmc+EIpnNJMUDpbgtEVmmR9KV0Kim26jK+o=";
        httpfs = "sha256-C/tr78xHCNQs9omOR/5eoz6YP5SQx9oel2DowqcbYOs=";
        vss = "sha256-7QQd4U6AYpM+lcEPp9GnQRcIGyTWgHdm84HqVq3cLQ8=";
      };
      aarch64-linux = {
        fts = "sha256-CWbByc+3mIRbUxF+p/P9chD7VF1jsSc5YwdaS1YxGlo=";
        httpfs = "sha256-Zi6W/mw5ckvnl3ZJMUuS6t86mgxhJ8Oj6WYRSA1q0Es=";
        vss = "sha256-33kUc1yaCFlVm/Tl/NaYmZQcLY/TWogfGgk2hVXXnKg=";
      };
      x86_64-linux = {
        fts = "sha256-7V5jmu5QcN7gtY9gMiOTwYYcXILVcWQZIGXvdY8TcbU=";
        httpfs = "sha256-eGuOGuqbSbswctup9VPYTBqaoELpNREkuz7CdTsiEic=";
        vss = "sha256-kBSQaD6GswG9vUT7setZzuxjO9K0Av8x7penFf1q5gs=";
      };
    };
    "1.5.2" = {
      aarch64-darwin = {
        fts = "sha256-3qfPgeO1vlZGEZhsF7XNWB8QdQIAjw1VpDo7QDj/QG8=";
        httpfs = "sha256-LjTucjsqd7zUguvLf1gwNpTmZ9Y8eLKnpGmbMYCmknc=";
        vss = "sha256-dhJqDwyiX2Kn+8fyhAPoVSIXOOyZsZVxBuzzsTEECVg=";
      };
      aarch64-linux = {
        fts = "sha256-v1xldr70oRIAzUDCD/nEXaenc+ayp5Ke8xcO0FqDaHY=";
        httpfs = "sha256-cmLjLB7ab4N6mgkWLQTQkAxSYUaioJ8l9InWSyttiy4=";
        vss = "sha256-zfTTjlF1yj+a3Ut8gjLL1ksjQbGL6jgFDd60CRguM60=";
      };
      x86_64-linux = {
        fts = "sha256-qwVqShexi83a68rUox9ydEfcBWOaTirMBmZC04QPfV4=";
        httpfs = "sha256-vBeR3L1CT8Y8UXE/8Yvm1dnIHYnPm5/4mR/AGzPOwaE=";
        vss = "sha256-WBT3JvzGe+tRmTGBNTbGespv4oqJPoNBM2ltPrXHUEY=";
      };
    };
  };
}
