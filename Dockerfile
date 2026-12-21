# syntax=docker/dockerfile:1.4
# zzcollab Dockerfile v0.3.0

# BASE_IMAGE is parsed out of this file by the project Makefile ('make r'
# derives the profile label from it); keep it even though the FROM below uses
# a fully-substituted literal and does not reference the ARG.
ARG BASE_IMAGE=rocker/tidyverse

FROM rocker/tidyverse:4.5.2@sha256:4813816ad695004b738ccfff8513ce43f017e6fe78fb273aafd0bee4d4e1070a

# OCI image labels for reproducibility provenance and tooling integration.
# base_digest records the resolved sha256 of the rocker base at build time;
# ppm_snapshot records the dated PPM URL used to pin package binaries. The
# image.created label is deliberately not written here: a timestamp in this
# file would change its text, and so any hash of it, on every regeneration.
# 'zzcollab rebuild' adds it as a build-time --label instead.
LABEL org.opencontainers.image.licenses="GPL-3.0-or-later" \
      zzcollab.template.version="0.3.0" \
      zzcollab.r.version="4.5.2" \
      zzcollab.base.image="rocker/tidyverse:4.5.2" \
      zzcollab.base.digest="sha256:4813816ad695004b738ccfff8513ce43f017e6fe78fb273aafd0bee4d4e1070a" \
      zzcollab.ppm.snapshot="2026-11-15" \
      zzcollab.install.mode="renv"

ARG USERNAME=analyst
ARG DEBIAN_FRONTEND=noninteractive

# RENV_PATHS_LIBRARY is outside the project bind-mount so the baked library
# is not shadowed at runtime. ZZCOLLAB_AUTO_RESTORE=false disables the
# startup restore so the image library is authoritative. OMP_NUM_THREADS=1
# runs OpenMP-threaded code (including OpenMP builds of OpenBLAS) serially,
# so reduction order, and hence floating-point results, does not depend on
# the host's core count. Override per run if speed matters more than
# bit-level agreement.
ENV LANG=en_US.UTF-8 LC_ALL=en_US.UTF-8 TZ=UTC \
    OMP_NUM_THREADS=1 \
    RENV_PATHS_LIBRARY=/opt/renv/library \
    RENV_PATHS_CACHE=/opt/renv/cache \
    RENV_CONFIG_REPOS_OVERRIDE="https://packagemanager.posit.co/cran/__linux__/noble/2026-11-15" \
    ZZCOLLAB_CONTAINER=true \
    ZZCOLLAB_INSTALL_MODE=renv \
    ZZCOLLAB_AUTO_RESTORE=false \
    XDG_CACHE_HOME=/tmp

# No additional system dependencies required

# Configure R to use Posit Package Manager for pre-compiled binaries
RUN echo 'options(repos = c(CRAN = "https://packagemanager.posit.co/cran/__linux__/noble/2026-11-15"))' \
        >> /usr/local/lib/R/etc/Rprofile.site && \
    echo 'options(HTTPUserAgent = sprintf("R/%s R (%s)", getRversion(), paste(getRversion(), R.version["platform"], R.version["arch"], R.version["os"])))' \
        >> /usr/local/lib/R/etc/Rprofile.site

# Install R dev tooling only (languageserver/styler/lintr, config-gated;
# never in renv.lock). Project packages come from renv::restore(), not here.
RUN R -e "install.packages(c('languageserver'), Ncpus = max(1L, parallel::detectCores()))"

# Install TeX Live with rocker's own script, which the tidyverse image
# bundles and which is what rocker runs to build verse on top of tidyverse.
# Preferred over tinytex::install_tinytex(): that validates its result
# against default_inst() (~/.TinyTeX) rather than the dir= it was given, so
# it reports failure on a complete tree, and its tlmgr path add step is the
# one rocker deliberately disabled upstream. The script installs
# scheme-infraonly to /usr/local/texlive with trees under /opt/texlive,
# creates the arch-agnostic bin/linux symlink, opens the trees to
# root:staff, and appends PATH to Renviron.site so R sessions find tlmgr
# and the engines. bookdown and curl are in verse but not tidyverse.
#
# The repository argument pins TeX Live, and is not optional in practice.
# The script defaults to https://mirror.ctan.org, a redirector resolving to
# an arbitrary mirror per build. That leaves the TeX package set unpinned
# and fails outright in two observed ways: a mirror whose certificate this
# image cannot verify, and a mirror serving a TeX Live release mismatched
# against the local install, which makes tlmgr refuse to install anything.
# A frozen tlnet-final snapshot pins TeX Live the way
# RENV_CONFIG_REPOS_OVERRIDE above pins CRAN.
#
# Pinning to one host trades mirror roulette for a single point of failure,
# so try several. PINNED holds hosts serving the bit-identical snapshot,
# confirmed by comparing tlpkg/texlive.tlpdb.sha512 (2fb7adc5...), so
# substituting one for another changes nothing and needs no announcement.
# FALLBACK is the same TeX Live release but a different day's snapshot: it
# keeps a build working when the pinned hosts are down, but the package set
# is not bit-identical, so taking it is reported loudly. A rolling mirror is
# never an acceptable fallback, because unpinning silently is worse than
# failing: better to stop and let someone refresh the snapshot deliberately.
RUN <<'TEXLIVE'
set -eu
# Refresh the apt lists unconditionally. install_texlive.sh apt-installs
# wget, perl and xzdec, but only runs apt-get update when it detects the
# lists are empty, and that detection misses the state the pandoc and
# quarto steps above leave behind (both end with rm -rf
# /var/lib/apt/lists/*). Without this the script fails on rocker/r-ver with
# "Package 'perl' has no installation candidate" and "Unable to locate
# package xzdec". The script removes the lists again when it finishes.
apt-get update
# wget is also needed by the mirror probe below, before the script runs at
# all. rocker/tidyverse and rocker/verse ship it; r-ver and rstudio do not,
# and this step is reachable from any of them now that TeX is gated on the
# pdf capability rather than on the base image.
command -v wget >/dev/null 2>&1 || \
  apt-get install -y --no-install-recommends wget ca-certificates

PINNED='https://ftp.tu-chemnitz.de/pub/tug/historic/systems/texlive/2025/tlnet-final
https://ftp.math.utah.edu/pub/tex/historic/systems/texlive/2025/tlnet-final'
FALLBACK='https://texlive.info/tlnet-archive/2025/11/06/tlnet'

repo=''
for r in $PINNED; do
  if wget -q --spider --timeout=20 --tries=2 "$r/install-tl-unx.tar.gz"; then
    repo="$r"
    break
  fi
  echo "notice: pinned TeX Live mirror unreachable, trying next: $r"
done

if [ -z "$repo" ]; then
  for r in $FALLBACK; do
    if wget -q --spider --timeout=20 --tries=2 "$r/install-tl-unx.tar.gz"; then
      repo="$r"
      echo "WARNING: every pinned TeX Live mirror is unreachable."
      echo "WARNING: falling back to $r"
      echo "WARNING: same TeX Live release, but NOT the bit-identical"
      echo "WARNING: snapshot, so the TeX package set may differ slightly."
      break
    fi
  done
fi

if [ -z "$repo" ]; then
  echo "ERROR: no pinned TeX Live snapshot is reachable." >&2
  echo "ERROR: refusing to fall back to a rolling CTAN mirror, which would" >&2
  echo "ERROR: unpin the TeX package set and can serve a release mismatched" >&2
  echo "ERROR: against install-tl. Refresh the snapshot URLs instead." >&2
  exit 1
fi

echo "TeX Live repository: $repo"
/rocker_scripts/install_texlive.sh "$repo"
R -e "install.packages(c('curl', 'bookdown'))"
TEXLIVE

# Renviron.site (written above) only covers R sessions. Add the stable
# arch-agnostic bin/linux symlink to PATH as well so a shell-side
# 'quarto render --to pdf' finds lualatex without going through R.
ENV PATH="/usr/local/texlive/bin/linux:${PATH}"

# Pre-bake the LaTeX package closure at build time (as root, where tlmgr can
# write) so PDF rendering works for the non-root user with no runtime install.
# The closure is installed in one bulk tlmgr pass: relying on tinytex to
# discover packages lazily during a render installs them one at a time, and
# each missing .sty triggers a full pdflatex recompile (~14s x ~24 packages,
# ~5 min of build). A single tlmgr call fetches them in ~20-30s; the render
# below then finds everything present and acts as a fast smoke test that also
# self-heals any package this list omits.
#
# lualatex-math and unicode-math are required because quarto renders PDF with
# lualatex by default, which the warm-up renders below also exercise. The
# earlier warm-ups covered only pdflatex and xelatex, so the first real
# 'quarto render --to pdf' was left to install them at run time.
#
# tcolorbox, pdfcol, fontawesome5, and luatexbase are Quarto's own PDF
# template dependencies (callout boxes under lualatex), not exercised by
# any of the three rmarkdown/bookdown warm-up documents below, which have
# no callout equivalent. They are pre-installed here but not self-tested
# by a render the way the rest of this list is.
RUN <<'WARMUP'
set -eu
R -e "tinytex::tlmgr_install(c('amsfonts','booktabs','setspace','multirow','wrapfig','float','colortbl','pdflscape','tabu','varwidth','threeparttable','threeparttablex','environ','trimspaces','ulem','makecell','mathtools','fancyhdr','caption','enumitem','fp','pgf','pgfplots','siunitx','lineno','lualatex-math','unicode-math','tcolorbox','pdfcol','fontawesome5','luatexbase'))"
d=/tmp/texwarmup
mkdir -p "$d"
cat > "$d/01-report.Rmd" <<'RMD'
---
title: warm-up report
output:
  bookdown::pdf_document2:
    number_sections: true
header-includes:
  - \usepackage{setspace}
---
# Section
Math $\alpha \in \mathbb{R}$ and $\sum_{i=1}^{n} x_i^2$.
```{r}
knitr::kable(head(mtcars, 3), booktabs = TRUE)
```
RMD
cat > "$d/02-kitchensink.Rmd" <<'RMD'
---
title: warm-up kitchen sink
output:
  pdf_document:
    latex_engine: xelatex
    extra_dependencies:
      - booktabs
      - longtable
      - array
      - multirow
      - wrapfig
      - float
      - colortbl
      - pdflscape
      - tabu
      - threeparttable
      - threeparttablex
      - ulem
      - makecell
      - xcolor
      - amsmath
      - amssymb
      - amsfonts
      - mathtools
      - hyperref
      - geometry
      - fancyhdr
      - caption
      - subcaption
      - graphicx
      - multicol
      - setspace
      - enumitem
      - tikz
      - pgfplots
      - siunitx
---
# Kitchen sink
Math $\mathcal{N}(\mu, \sigma^2)$.
RMD
cat > "$d/03-lualatex.Rmd" <<'RMD'
---
title: warm-up lualatex
output:
  pdf_document:
    latex_engine: lualatex
    extra_dependencies:
      - unicode-math
      - amsmath
---
# LuaLaTeX
Math $\mathcal{N}(\mu, \sigma^2)$ and $\sum_{i=1}^{n} x_i^2$.
RMD
R -e 'options(tinytex.install_packages = TRUE); for (f in list.files("/tmp/texwarmup", pattern = "[.]Rmd$", full.names = TRUE)) rmarkdown::render(f, quiet = TRUE)'
rm -rf "$d"
# Re-open the TeX trees. install_texlive.sh chmods them, but every root-run
# tlmgr call above rewrites texlive.tlpdb as root-owned 0644, which leaves
# the non-root user unable to run tlmgr at all. Without this, tinytex's
# run-time self-heal for any package the list above omits fails with
# 'open(>/usr/local/texlive/tlpkg/texlive.tlpdb) failed: Permission denied'.
chmod -R 777 /usr/local/texlive /opt/texlive
WARMUP

# Disable renv sandbox so rocker's site-library packages (tidyverse, etc.)
# remain visible alongside the renv project library. Placed after tools_install
# (which contains the LaTeX WARMUP) to avoid busting its BuildKit cache layer
# on every config change.
RUN echo 'options(renv.config.sandbox.enabled = FALSE)' \
        >> /usr/local/lib/R/etc/Rprofile.site

# Dependency install (self-adapting, INSTALL_MODE=renv). The block
# below is emitted by generation-time branch on renv.lock presence. In renv
# mode, tools_install above runs BEFORE renv::init so IDE tools are in the
# system library; renv::init then activates renv and routes later installs to
# RENV_PATHS_LIBRARY.
RUN R -e "install.packages('renv')"
# 0777 so the non-root run user can hydrate/snapshot into the library (F-2);
# single-user research container, so world-writable here is acceptable.
RUN mkdir -p /opt/renv/library /opt/renv/cache && chmod 777 /opt/renv/library /opt/renv/cache
COPY renv.lock renv.lock
# RENV_LOCK_HASH is passed by the builder as a digest of renv.lock. Declaring
# it here and referencing it in the RUN below makes the restore layer's cache
# key depend on the lockfile content, so renv::restore() re-runs whenever
# renv.lock changes. This guards against BuildKit serving a stale restore
# layer, which would otherwise bake a library that silently diverges from the
# lockfile (and from the image's content-addressable hash label).
ARG RENV_LOCK_HASH=unknown
# renv::init creates the platform-specific library directory structure that
# renv::restore() requires to link packages from the cache.
RUN echo "renv.lock hash: ${RENV_LOCK_HASH}" &&     R -e "renv::init(bare=TRUE, force=TRUE, restart=FALSE); renv::restore(exclude = 'renv')"

# Make the baked renv library discoverable to R sessions started OUTSIDE the
# project root. 'quarto render analysis/report' (archetype: book) spawns R with
# the working directory inside analysis/report/, which has no project .Rprofile to
# source renv/activate.R, so renv never puts /opt/renv/library on .libPaths().
# Rprofile.site is sourced regardless of cwd, so add the baked library here.
# Guarded by dir.exists, so non-renv (e.g. minimal) images are unaffected. Does
# not touch 'Rscript --vanilla' sessions (they skip the site file); the render
# CI heredoc keeps its own .libPaths() shim for that reason.
RUN echo 'local({ lib <- Sys.glob(file.path(Sys.getenv("RENV_PATHS_LIBRARY", "/opt/renv/library"), "*", "*", "*"))[1]; if (length(lib) == 1L && !is.na(lib) && nzchar(lib) && dir.exists(lib)) .libPaths(unique(c(lib, .libPaths()))) })' \
        >> /usr/local/lib/R/etc/Rprofile.site

# Install zzrenvcheck as a validation tool (system library, outside project renv).
# Installed post-build via make install-zzrenvcheck to avoid GitHub/network
# issues during docker build on cloud-mounted filesystems.


# Create non-root user, in the 'staff' group. rocker/verse owns its TeX tree
# (/opt/texlive, /usr/local/texlive) as root:staff and makes it group-writable,
# so a render that installs LaTeX packages at run time (tinytex) needs the run
# user to be in 'staff'; otherwise tlmgr/fmtutil fail with permission errors.
# Own the renv library AND cache (populated as root by the restore above) so the
# run user can hydrate/snapshot into them; the earlier chmod is non-recursive
# and predates the restore, so it does not cover the package subdirectories (F-2).
RUN useradd --create-home --shell /bin/bash --groups staff ${USERNAME} && \
    chown -R ${USERNAME}:${USERNAME} /usr/local/lib/R/site-library /opt/renv

USER ${USERNAME}
WORKDIR /home/${USERNAME}/project

CMD ["R", "--quiet"]
