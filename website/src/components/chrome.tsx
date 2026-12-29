// Copyright 2026 Noah Qin
//
// Licensed under the Apache License, Version 2.0 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
//
//     http://www.apache.org/licenses/LICENSE-2.0
//
// Unless required by applicable law or agreed to in writing, software
// distributed under the License is distributed on an "AS IS" BASIS,
// WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
// See the License for the specific language governing permissions and
// limitations under the License.
//
// SPDX-License-Identifier: Apache-2.0

import { dictionary, languages } from "@/lib/i18n";
import { appIcon, download, href, repository } from "@/lib/site";
export function Header({ lang, slug = "" }: { lang: string; slug?: string }) {
  const d = dictionary(lang);
  return (
    <>
      <a className="skip" href="#main">
        {d.skip}
      </a>
      <header className="site-header">
        <div className="header-inner">
          <a className="wordmark" href={href(lang)}>
            <img src={appIcon} alt="" width="40" height="40" />
            Corta
          </a>
          <nav aria-label={d.home}>
            <a
              aria-current={slug && slug !== "changelog" ? "page" : undefined}
              href={href(lang, "user-guide")}
            >
              {d.docs}
            </a>
            <a
              aria-current={slug === "changelog" ? "page" : undefined}
              href={href(lang, "changelog")}
            >
              {d.changelog}
            </a>
            <a className="github" href={repository}>
              GitHub ↗
            </a>
          </nav>
          <details className="language">
            <summary>
              <svg
                aria-hidden="true"
                width="16"
                height="16"
                viewBox="0 0 20 20"
                fill="none"
                stroke="currentColor"
                strokeWidth="1.5"
              >
                <circle cx="10" cy="10" r="8" />
                <ellipse cx="10" cy="10" rx="3.5" ry="8" />
                <path d="M2 10h16" />
              </svg>
              {languages.find((l) => l.code === lang)?.name}
              <svg
                width="12"
                height="12"
                viewBox="0 0 12 12"
                fill="none"
                aria-hidden="true"
                focusable="false"
              >
                <path
                  d="m3 4.5 3 3 3-3"
                  stroke="currentColor"
                  strokeWidth="1.5"
                  strokeLinecap="round"
                  strokeLinejoin="round"
                />
              </svg>
            </summary>
            <nav aria-label={d.language}>
              {languages.map((l) => (
                <a
                  key={l.code}
                  href={href(l.code, slug)}
                  lang={l.code}
                  hrefLang={l.code}
                  aria-current={l.code === lang ? "true" : undefined}
                >
                  {l.name}
                  {l.code === lang ? " ✓" : ""}
                </a>
              ))}
            </nav>
          </details>
          <a className="button small" href={download}>
            {d.download}
            <span aria-hidden="true"> ↗</span>
          </a>
        </div>
      </header>
    </>
  );
}
export function Footer({ lang }: { lang: string }) {
  const d = dictionary(lang);
  return (
    <footer className="footer">
      <div>
        <a className="wordmark" href={href(lang)}>
          Corta
        </a>
        <p>{d.footer}</p>
      </div>
      <nav>
        <a href={href(lang, "user-guide")}>{d.docs}</a>
        <a href={href(lang, "changelog")}>{d.changelog}</a>
        <a href={repository}>{d.openSource} ↗</a>
      </nav>
    </footer>
  );
}
