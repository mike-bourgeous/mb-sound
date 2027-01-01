FROM docker.io/library/ruby:4.1.0

ARG DEBIAN_FRONTEND=none
RUN apt-get -y update && apt-get -y upgrade && apt-get -y --no-install-recommends install \
	build-essential bash-completion git pkgconf vim less ripgrep jq valgrind \
	libsamplerate0-dev libasound2-dev libjack-jackd2-dev jackd2 ffmpeg \
	avldrums.lv2-soundfont timgm6mb-soundfont fluid-soundfont-gm \
	pipewire pipewire-jack \
	poppler-utils mupdf-tools qpdf

COPY .bash_aliases /root/.bash_aliases
COPY .bashrc /root/.bashrc

# TODO: Don't copy in tmp/
# The repo has the path that other projects' containers know it by, so a path
# in shared notes means one thing everywhere; /app, its path before, leads there.
RUN mkdir /mb-sound && ln -s /mb-sound /app
COPY . /mb-sound
RUN cd /mb-sound && bundle install && bundle exec rake clean compile

VOLUME /mb-sound
WORKDIR /

# mb-sound: no audio devices in the container
ENV OUTPUT_TYPE=null

# Mountain Time is the project's clock for dated folders, notes, and listings
# (maintainer, 2026-11-17); the link and /etc/timezone are for tools that do
# not read TZ.
ENV TZ=America/Denver
RUN ln -sfn /usr/share/zoneinfo/$TZ /etc/localtime && echo $TZ > /etc/timezone

# Claude
ENV IS_DEMO=1
# Per-machine config at /claude, with shared folders mounted inside it by
# dock.sh (see the comment at the top of dock.sh).
ENV CLAUDE_CONFIG_DIR=/claude
RUN mkdir -p /claude && curl -fsSL https://claude.ai/install.sh | bash

# GitHub: per-machine config at /gh, mounted by dock.sh from LOCAL_GH (see
# the comment at the top of dock.sh)
ENV GH_CONFIG_DIR=/gh
RUN mkdir -p /gh && \
	wget https://github.com/cli/cli/releases/download/v2.102.0/gh_2.102.0_linux_amd64.deb && \
	dpkg -i gh_2.102.0_linux_amd64.deb && \
	rm gh_2.102.0_linux_amd64.deb

# Git identity for commits made in the container (dock.sh passes the host's
# `git config user.name`/`user.email`; empty means none, as before).  Last so
# a change of identity doesn't rebuild the layers above.
ARG GIT_USER_NAME=
ARG GIT_USER_EMAIL=
RUN if [ -n "$GIT_USER_NAME" ]; then git config --system user.name "$GIT_USER_NAME"; fi && \
	if [ -n "$GIT_USER_EMAIL" ]; then git config --system user.email "$GIT_USER_EMAIL"; fi

WORKDIR /mb-sound
CMD /bin/bash
