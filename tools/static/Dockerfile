# Dockerfile - Alpine toolchain for a static musl darkc.
FROM alpine:3.22
ARG OCAML_VERSION=5.5.2
ARG OCAML_CONFIGURE=
RUN apk add --no-cache build-base bash curl git m4 perl python3 pkgconf linux-headers \
      opam gmp-dev sqlite-dev sqlite-static zstd xz binutils
WORKDIR /ocaml-build
RUN curl --fail --location --retry 2 \
      "https://github.com/ocaml/ocaml/archive/refs/tags/${OCAML_VERSION}.tar.gz" --output ocaml.tar.gz && \
    echo "bb3ffef5e4fce4f04915b9f254f570663311e1f227fd669aa87a5ef7de9a1523  ocaml.tar.gz" | sha256sum -c && \
    tar xzf ocaml.tar.gz --strip-components=1 && \
    ./configure --prefix=/opt/ocaml $OCAML_CONFIGURE && make -j1 world.opt && make install && \
    cd / && rm -rf /ocaml-build
RUN adduser -D -u 1000 agent
USER agent
ENV HOME=/home/agent
ENV PATH=/home/agent/.opam/dark/bin:/opt/ocaml/bin:$PATH
ENV OPAM_SWITCH_PREFIX=/home/agent/.opam/dark OCAMLPATH=/home/agent/.opam/dark/lib
ENV CAML_LD_LIBRARY_PATH=/home/agent/.opam/dark/lib/stublibs:/opt/ocaml/lib/ocaml/stublibs
RUN opam init --bare --disable-sandboxing --yes && opam switch create dark ocaml-system.${OCAML_VERSION} --yes
COPY dependencies.lock /tmp/dependencies.lock
# Topkg's internal ocamlbuild jobs can race when compiling Uucp interfaces.
RUN printf '#!/bin/sh\nexec ocamlbuild "$@" -j 1\n' > /tmp/serial-ocamlbuild && \
    chmod 0755 /tmp/serial-ocamlbuild && \
    sed "/^[[:space:]]*#/d; /^[[:space:]]*$/d; /^ocamlformat/d; /^ocp-indent/d; /^dune-compiledb/d" /tmp/dependencies.lock | \
    xargs env HOST_OS_OCAMLBUILD=/tmp/serial-ocamlbuild opam install --switch=dark --yes --jobs=1 --no-depexts && \
    rm /tmp/serial-ocamlbuild
USER root
RUN apk add --no-cache gmp-static
USER agent
WORKDIR /work
