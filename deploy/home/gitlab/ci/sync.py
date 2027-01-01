#!/usr/bin/env python3
"""GitHubのブランチを自宅のGitLabへ写し、テストの合否をGitHubに付ける。

kakeibo/sync の定期ジョブが10分ごとに実行する。取得するのはフォーク本体のブランチだけで、
他人のプルリクエスト（refs/pull/*）は取得しない。mainに取り込み済みのブランチは写さない。
"""

import json
import os
import subprocess
import sys
import tempfile
import urllib.error
import urllib.parse
import urllib.request

GITHUB = os.environ.get("GITHUB_URL", "https://github.com/macky34/sure.git")
GITHUB_API = os.environ.get("GITHUB_API", "https://api.github.com/repos/macky34/sure")
CONTEXT = "home-gitlab"
# GitLab側だけにあり、家計簿に反映する版を指す
PRODUCTION = "production"
STATES = {"success": "success", "failed": "failure", "canceled": "error"}
RUNNING = {"created", "waiting_for_resource", "preparing", "pending", "running"}
DESCRIPTIONS = {
    "pending": "自宅のGitLabでテスト中",
    "success": "自宅のGitLabでテストに合格",
    "failure": "自宅のGitLabでテストに失敗",
    "error": "自宅のGitLabでテストが中止された",
}


def git(*args, cwd=None, check=True):
    result = subprocess.run(["git", *args], cwd=cwd, capture_output=True, text=True, check=False)
    if check and result.returncode:
        # URLにトークンが入るため、引数は出さない
        raise SystemExit(f"git {args[0]} に失敗しました: {hide(result.stderr)}")
    return result


def hide(text):
    for name in ("SURE_TOKEN", "GITHUB_TOKEN"):
        if os.environ.get(name):
            text = text.replace(os.environ[name], "***")
    return text


def request(url, headers, data=None):
    body = json.dumps(data).encode() if data is not None else None
    call = urllib.request.Request(url, data=body, headers={"Content-Type": "application/json", **headers})
    with urllib.request.urlopen(call, timeout=60) as response:
        return json.load(response)


def heads(url):
    lines = git("ls-remote", "--heads", url).stdout.splitlines()
    return {ref.removeprefix("refs/heads/"): sha for sha, ref in (line.split("\t") for line in lines)}


def plan(source, target, merged):
    """写すブランチ（mainが先）と、消すブランチを返す。"""
    wanted = {
        name: sha for name, sha in source.items()
        if name != PRODUCTION and (name == "main" or sha not in merged)
    }
    push = sorted((name for name, sha in wanted.items() if target.get(name) != sha), key=lambda n: (n != "main", n))
    delete = sorted(name for name in target if name not in wanted and name not in ("main", PRODUCTION))
    return wanted, push, delete


def sync(gitlab):
    source, target = heads(GITHUB), heads(gitlab)
    if "main" not in source:
        raise SystemExit("GitHubの main が見つかりません。何も変えずに終わります")
    with tempfile.TemporaryDirectory() as repo:
        git("init", "--quiet", "--bare", repo)
        merged = set()
        if any(target.get(name) != sha for name, sha in source.items()):
            # 取り込み済みかを調べるだけなら、ファイルの中身は要らない
            fetch(repo, "--filter=tree:0")
            # 一覧を取ったあとにGitHubで動いた分は、次の回で写す
            source = {name: sha for name, sha in source.items() if exists(repo, sha)}
            merged = set(git("rev-list", source["main"], cwd=repo).stdout.split())
        wanted, push, delete = plan(source, target, merged)
        if push:
            fetch(repo, "--refetch")
        for name in push:
            git("push", "--quiet", "--force", gitlab, f"{source[name]}:refs/heads/{name}", cwd=repo)
            print(f"写しました: {name} {source[name][:12]}")
        for name in delete:
            git("push", "--quiet", gitlab, f":refs/heads/{name}", cwd=repo)
            print(f"消しました: {name}")
    return wanted


def fetch(repo, *options):
    git("fetch", "--quiet", "--no-tags", *options, GITHUB, "+refs/heads/*:refs/heads/*", cwd=repo)


def exists(repo, sha):
    return git("cat-file", "-e", f"{sha}^{{commit}}", cwd=repo, check=False).returncode == 0


def result_of(pipelines):
    """同じコミットの最新のパイプラインを、GitHubの状態の名前にする。"""
    if not pipelines:
        return None
    status = max(pipelines, key=lambda item: item["id"])["status"]
    if status in RUNNING:
        return "pending"
    # 反映のボタンを待っているだけなら、テストは通っている
    return "success" if status == "manual" else STATES.get(status)


def report(api, wanted):
    token = os.environ.get("GITHUB_TOKEN")
    if not token:
        print("GITHUB_TOKEN がないため、合否はGitHubに付けません")
        return
    gitlab_headers = {"PRIVATE-TOKEN": os.environ["SURE_TOKEN"]}
    github_headers = {"Authorization": f"Bearer {token}", "Accept": "application/vnd.github+json",
                      "User-Agent": "kakeibo-sync"}
    for name, sha in wanted.items():
        state = result_of(request(f"{api}/pipelines?sha={sha}&ref={urllib.parse.quote(name, safe='')}", gitlab_headers))
        if state is None:
            continue
        posted = request(f"{GITHUB_API}/commits/{sha}/status?per_page=100", github_headers)["statuses"]
        if any(item["context"] == CONTEXT and item["state"] == state for item in posted):
            continue
        # 公開リポジトリなので、自宅のアドレスは載せない
        request(f"{GITHUB_API}/statuses/{sha}", github_headers,
                {"state": state, "context": CONTEXT, "description": DESCRIPTIONS[state]})
        print(f"合否を付けました: {name} {state}")


def main():
    host = os.environ["CI_SERVER_HOST"]
    token = os.environ["SURE_TOKEN"]
    git("config", "--global", f"http.https://{host}/.sslCAInfo", os.environ["CI_SERVER_TLS_CA_FILE"])
    os.environ["SSL_CERT_FILE"] = bundle(os.environ["CI_SERVER_TLS_CA_FILE"])
    wanted = sync(f"https://sync:{token}@{host}/kakeibo/sure.git")
    try:
        report(f"https://{host}/api/v4/projects/kakeibo%2Fsure", wanted)
    except urllib.error.HTTPError as error:
        sys.exit(f"合否を付けられませんでした: HTTP {error.code} {error.url}")


def bundle(home_ca):
    """公開の認証局と自宅の認証局を、両方信頼する。"""
    path = os.path.join(tempfile.mkdtemp(), "ca.pem")
    with open(path, "w") as out:
        for source in (os.environ.get("SSL_CERT_FILE", "/etc/ssl/certs/ca-certificates.crt"), home_ca):
            with open(source) as file:
                out.write(file.read() + "\n")
    return path


if __name__ == "__main__":
    main()
