FROM debian:bookworm-slim AS build

RUN apt-get update && apt-get install -y --no-install-recommends \
    autotools-dev build-essential bzip2 ca-certificates ccache curl libatomic-ops-dev libedit-dev libncurses-dev \
    && rm -rf /var/lib/apt/lists/*

WORKDIR /build/icu
# Match the ICU collation version used by jacobalberty/firebird 2.5.9.
RUN curl -fsSL --retry 3 -o icu.tgz https://github.com/unicode-org/icu/releases/download/release-52-2/icu4c-52_2-src.tgz \
    && echo '16f92112105e6170cbfa834d5767a4a7a5a028c0cecf5f3ebd7f4dc46256ea84  icu.tgz' | sha256sum -c - \
    && tar -xf icu.tgz --strip-components=1 \
    && cd source \
    && CXXFLAGS='-O2 -std=gnu++03' ./configure --prefix=/usr/local --disable-layout --disable-extras --disable-tests --disable-samples \
    && make -j"$(nproc)" && make install && ldconfig

WORKDIR /build/firebird
RUN curl -fsSL --retry 3 -o firebird.tar.bz2 https://github.com/FirebirdSQL/firebird/releases/download/R2_5_9/Firebird-2.5.9.27139-0.tar.bz2 \
    && echo '46ee37b14b44f3e45cd286b739f92e9366643f52bef51a131cc973a6980d9481  firebird.tar.bz2' | sha256sum -c - \
    && tar -xf firebird.tar.bz2 --strip-components=1 \
    && cp /usr/share/misc/config.guess /usr/share/misc/config.sub builds/make.new/config/

ARG FIREBIRD_VARIANT=ss
# Keep upstream build phases serial; parallelize compilation within each phase.
RUN --mount=type=cache,target=/root/.cache/ccache \
    case "$FIREBIRD_VARIANT" in \
        sc) set -- --disable-superserver ;; \
        ss) set -- --enable-superserver ;; \
        *) echo "FIREBIRD_VARIANT must be sc or ss" >&2; exit 1 ;; \
    esac \
    && export PATH="/usr/lib/ccache:$PATH" \
    && CXX='g++ -std=gnu++03' CFLAGS=-fcommon ./configure "$@" \
    --prefix=/usr/local/firebird --with-system-editline --with-system-icu \
    --with-fbsbin=/usr/local/firebird/bin --with-fbintl=/usr/local/firebird/intl \
    --with-fbhelp=/usr/local/firebird/help --with-fbsample-db=/usr/local/firebird/examples/empbuild \
    --with-fbudf=/usr/local/firebird/UDF --with-fblib=/usr/local/firebird/lib \
    --with-fbconf=/firebird/etc --with-fbsecure-db=/firebird/system --with-fblog=/firebird/log \
    --with-fbglock=/var/firebird/run --with-fbmsg=/usr/local/firebird --with-fbplugins=/usr/local/firebird \
    && printf '\n.NOTPARALLEL:\n' >> gen/Makefile \
    && printf '\n$(FIREBIRD)/examples/README: $(EMPLOYEE_DB)\n' >> gen/examples/Makefile.examples \
    && make -j"$(nproc)"

# SS keeps its public tools client-only and uses private embedded tools to bootstrap offline.
RUN --mount=type=cache,target=/root/.cache/ccache \
    export PATH="/usr/lib/ccache:$PATH" \
    && make -C gen -f Makefile.install buildImageDir \
    && if [ "$FIREBIRD_VARIANT" = ss ]; then \
        bootstrap=gen/buildroot/usr/local/firebird/bootstrap; \
        mkdir "$bootstrap" \
        && make -C gen -f Makefile.libfbembed -j"$(nproc)" libfbembed \
        && make -C gen -f Makefile.embed.isql -j"$(nproc)" ISQL="../$bootstrap/isql" isql \
        && make -C gen -f Makefile.embed.util -j"$(nproc)" GSEC="../$bootstrap/gsec" gsec \
        && cp -a gen/firebird/lib/libfbembed.so* "$bootstrap/" \
        && strip --strip-unneeded "$bootstrap/isql" "$bootstrap/gsec" "$bootstrap/libfbembed.so" \
        && chmod 0700 "$bootstrap"; \
    fi \
    && mv gen/buildroot/firebird gen/buildroot/usr/local/firebird/skel \
    && mkdir -p gen/buildroot/usr/local/lib \
    && cp -a /usr/local/lib/libicudata.so.52* /usr/local/lib/libicui18n.so.52* /usr/local/lib/libicuuc.so.52* gen/buildroot/usr/local/lib/ \
    && cp /build/icu/license.html gen/buildroot/usr/local/firebird/doc/ICU-LICENSE.html

FROM debian:bookworm-slim
ENV PREFIX=/usr/local/firebird VOLUME=/firebird DBPATH=/firebird/data
ENV PATH="$PREFIX/bin:$PATH"
RUN apt-get update && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
    gosu libedit2 libncurses6 libstdc++6 netbase netcat-openbsd openssl tzdata \
    && rm -rf /var/lib/apt/lists/* \
    && groupadd --system --gid 84 firebird \
    && useradd --system --uid 84 --gid firebird --home-dir /firebird --shell /usr/sbin/nologin firebird
COPY --from=build /build/firebird/gen/buildroot/usr/local/ /usr/local/
RUN printf '%s\n' "$PREFIX/lib" > /etc/ld.so.conf.d/firebird.conf && ldconfig \
    && install -d -o firebird -g firebird /var/firebird/run
COPY --chmod=0755 docker-entrypoint.sh docker-healthcheck.sh /usr/local/firebird/

VOLUME ["/firebird"]
EXPOSE 3050/tcp
HEALTHCHECK --interval=5s --timeout=3s CMD /usr/local/firebird/docker-healthcheck.sh
ENTRYPOINT ["/usr/local/firebird/docker-entrypoint.sh"]
CMD ["/usr/local/firebird/bin/fbguard"]
