ARG FEDORA_VERSION=latest
FROM fedora:${FEDORA_VERSION} AS builder

# Przyjmujemy dynamiczne wersje i adresy źródeł zebrane przez Cyber-Pająka (GitHub Actions)
ARG NVIDIA_VERSION
ARG NVIDIA_URL
ARG LINUX_VERSION
ARG EVDI_VERSION
ARG EVDI_URL
ARG LLL_URL
WORKDIR /build

# 1. Instalacja DNF5 i bazy narzędziowej
RUN dnf install -y dnf5 && \
    dnf5 copr enable -y @kernel-vanilla/fedora && \
    # zstd (program) i libzstd (biblioteka) musza miec ta sama wersje. Instalacja systemd-devel ciagnie
    # libzstd-devel z repo updates i podnosi libzstd, a program zstd (uzywany przez dracut i przez
    # nvidia.run --extract-only) zostawal w starszej wersji i konczyl prace bledem o wersji biblioteki.
    # Podnosimy oba razem, przed instalacja jadra.
    dnf5 upgrade -y zstd libzstd && \
    zstd --version && \
    mkdir -p /rpms/kernel && \
    # Pobieranie konkretnych wersji jądra wybiórczo pająkiem
    dnf5 download --destdir=/rpms/kernel \
        kernel-${LINUX_VERSION}* \
        kernel-core-${LINUX_VERSION}* \
        kernel-devel-${LINUX_VERSION}* \
        kernel-modules-${LINUX_VERSION}* \
        kernel-modules-core-${LINUX_VERSION}* \
        kernel-modules-extra-${LINUX_VERSION}* && \
    # Usunięcie domyślnego jądra Fedory, aby uniknąć konfliktów i mieć "czysty" build
    dnf5 remove -y kernel kernel-core kernel-modules kernel-devel && \
    # Instalacja pobranych pakietów oraz narzędzi kompilacji
    dnf5 install -y /rpms/kernel/*.rpm wget rpm-build make gcc gcc-c++ dkms findutils systemd-devel

# 2. Pobieranie sterownika NVIDIA (.run)
RUN mkdir -p /rpms/nvidia && \
    wget "${NVIDIA_URL}" -O /build/nvidia.run && \
    chmod +x /build/nvidia.run

# 3. Kompilacja modułów jądra NVIDIA z "Wytrychem" na Kernel 7.0+ i GCC 16
RUN KERNEL_VERSION=$(rpm -q --qf "%{VERSION}-%{RELEASE}.%{ARCH}\n" kernel-devel | grep "${LINUX_VERSION}" | head -n 1) && \
    echo "Kuję Pancerz Ochronny modułów NVIDII v${NVIDIA_VERSION} dla jądra ${KERNEL_VERSION}..." && \
    ./nvidia.run --extract-only && \
    cd NVIDIA-Linux-x86_64-${NVIDIA_VERSION}/kernel && \
    # OBJTOOL=true ignoruje błędy 'naked return' (MITIGATION_RETHUNK)
    # NV_EXTRA_CFLAGS wycisza nowe restrykcje GCC 16, aby ostrzeżenia nie przerywały buildu
    make -j$(nproc) \
        IGNORE_CC_MISMATCH=1 \
        OBJTOOL=true \
        SYSSRC=/usr/src/kernels/${KERNEL_VERSION} \
        SYSOUT=/usr/src/kernels/${KERNEL_VERSION} \
        NV_EXTRA_CFLAGS="-Wno-error -Wno-expansion-to-defined -Wno-implicit-function-declaration -Wno-incompatible-pointer-types -Wno-unused-function" \
        modules && \
    mkdir -p /rpms/kmods && \
    cp *.ko /rpms/kmods/

# 4. Kompilacja sterownika LenovoLegionLinux
RUN KERNEL_VERSION=$(rpm -q --qf "%{VERSION}-%{RELEASE}.%{ARCH}\n" kernel-devel | head -n 1) && \
    echo "Kompilacja LenovoLegionLinux dla jądra ${KERNEL_VERSION}..." && \
    wget "${LLL_URL}" -O lenovo.tar.gz && \
    mkdir lenovo && tar -xf lenovo.tar.gz --strip-components=1 -C lenovo && \
    cd lenovo/kernel_module && \
    make -j$(nproc) -C /usr/src/kernels/${KERNEL_VERSION} M=$(pwd) modules && \
    cp *.ko /rpms/kmods/

# 4b. Kompilacja modułu evdi (DisplayLink — wymagany przez Viture Beast XR)
RUN KERNEL_VERSION=$(rpm -q --qf "%{VERSION}-%{RELEASE}.%{ARCH}\n" kernel-devel | head -n 1) && \
    echo "Kompilacja evdi v${EVDI_VERSION} dla jądra ${KERNEL_VERSION}..." && \
    wget "${EVDI_URL}" -O evdi.tar.gz && \
    mkdir evdi && tar -xf evdi.tar.gz --strip-components=1 -C evdi && \
    cd evdi/module && \
    make -j$(nproc) -C /usr/src/kernels/${KERNEL_VERSION} M=$(pwd) modules && \
    cp evdi.ko /rpms/kmods/

# 5. Tworzenie Dummy RPM dla oszukania zależności Bazzite/uBlue
RUN echo "Name: kernel-nvidia" > /build/dummy.spec && \
    echo "Version: 99.99.99" >> /build/dummy.spec && \
    echo "Release: 1%{?dist}" >> /build/dummy.spec && \
    echo "Epoch: 3" >> /build/dummy.spec && \
    echo "Summary: Dummy package for kernel-nvidia to satisfy atomic dependencies" >> /build/dummy.spec && \
    echo "License: MIT" >> /build/dummy.spec && \
    echo "Provides: nvidia-kmod = 3:${NVIDIA_VERSION}" >> /build/dummy.spec && \
    echo "" >> /build/dummy.spec && \
    echo "%description" >> /build/dummy.spec && \
    echo "Dummy package to bypass version checks on Bazzite/uBlue." >> /build/dummy.spec && \
    echo "%files" >> /build/dummy.spec && \
    rpmbuild -ba /build/dummy.spec && \
    mkdir -p /rpms/dummy && \
    cp /root/rpmbuild/RPMS/*/*.rpm /rpms/dummy/

# 6. Eksport gotowych paczek do czystego obrazu
FROM scratch
COPY --from=builder /rpms/ /rpms/
