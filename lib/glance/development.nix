{
  lib,
  page,
  bookmarks,
  services,
  link,
  localUrl,
  serviceReady,
  titleLink,
  enabled,
  token,
  releases,
  rss,
  ...
}:
let
  project = "telometto/nix-config";
  repo = "https://github.com/${project}";
  activity =
    name: title: url: target: body:
    lib.optional (enabled name) (
      {
        type = "custom-api";
        inherit title;
        options.key = token name;
        cache = "5m";
        template = ''
          {{ $auth := printf "${
            if name == "github" then "Bearer" else "token"
          } %s" (.Options.StringOr "key" "") }}
          {{ $res := newRequest "${url}" | withHeader "Authorization" $auth | getResponse }}
          {{ if eq $res.Response.StatusCode 200 }}
          <ul class="list list-gap-4">{{ with $res.JSON }}${body}{{ end }}</ul>
          {{ else }}Activity unavailable{{ end }}
        '';
      }
      // target
    );
  notifications = ''
    {{ range .Array "" }}<li>{{ .String "repository.full_name" }} · {{ .String "subject.title" }}</li>
    {{ else }}No unread notifications{{ end }}
  '';
in
page
  {
    slug = "development";
    name = "Development";
  }
  [
    (bookmarks "Projects" (
      services [ "gitea" ]
      ++ [
        (link "nix-config" repo)
        (link "GitHub notifications" "https://github.com/notifications")
        (link "My pull requests" "https://github.com/pulls")
        (link "My issues" "https://github.com/issues")
        (link "CI runs" "${repo}/actions")
      ]
    ))
    (bookmarks "Reference" [
      (link "NixOS options" "https://search.nixos.org/options")
      (link "NixOS manual" "https://nixos.org/manual/nixos/stable/")
      (link "Nix tags" "https://github.com/NixOS/nix/tags")
      (link "Home Manager" "https://nix-community.github.io/home-manager/options.xhtml")
      (link "Noogle" "https://noogle.dev/")
    ])
  ]
  (
    [
      (
        {
          type = "repository";
          repository = project;
          pull-requests-limit = 5;
          issues-limit = 5;
          commits-limit = 3;
        }
        // lib.optionalAttrs (enabled "github") { token = token "github"; }
      )
    ]
    ++ activity "github" "GitHub inbox" "https://api.github.com/notifications?per_page=6" {
      title-url = "https://github.com/notifications";
    } notifications
    ++
      activity "github" "Recent CI failures"
        "https://api.github.com/repos/${project}/actions/runs?status=failure&per_page=5"
        { title-url = "${repo}/actions"; }
        ''
          {{ range .Array "workflow_runs" }}
          <li><a href="{{ .String "html_url" }}" rel="noreferrer">{{ .String "name" }} · {{ .String "head_branch" }}</a></li>
          {{ else }}No failed runs{{ end }}
        ''
    ++ lib.optionals (serviceReady "gitea") (
      activity "gitea" "Gitea inbox"
        "${localUrl "gitea"}/api/v1/notifications?limit=6&status-types=unread"
        (titleLink "gitea" "/notifications")
        notifications
    )
  )
  [
    releases
    (rss "NixOS" {
      Discourse = "https://discourse.nixos.org/latest.rss";
      NixOS = "https://nixos.org/blog/announcements-rss.xml";
    })
  ]
