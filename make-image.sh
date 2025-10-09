#!/bin/bash

OPENSBI_TAG="k230"
OPENSBI_REPO="https://github.com/k230-linux/opensbi.git"
U_BOOT_TAG="k230"
#U_BOOT_TAG="k230-linux"
U_BOOT_REPO="https://github.com/k230-linux/k230-vendor-uboot.git"
KERNEL_TAG="k230-v6.12.y"
KERNEL_REPO="https://github.com/k230-linux/k230-linux-kernel.git"

BASE_DIR=$(dirname $(readlink -f "$0"))

usage() {
    echo "Usage: $0 <build-directory> <stage-directory>"
    exit 1
}

if [[ -z "$2" ]]; then
    usage
fi

BUILD_DIR=$1
STAGE_DIR=$2

export CROSS_COMPILE=riscv64-unknown-linux-gnu-
export OPENSBI="$BUILD_DIR"/opensbi/build/platform/generic/firmware/fw_payload.bin
export ARCH=riscv

checkout() {
    local repo=$1
    local tag=$2
    local src=$BUILD_DIR/$3
    if [[ -d $src ]]; then
        (cd $src && git fetch && git checkout "$tag")
    else
        git clone --depth 1 --branch $tag $repo $src
    fi
}

checkout_all() {
    mkdir -p "$BUILD_DIR"
    checkout $OPENSBI_REPO $OPENSBI_TAG opensbi
    checkout $U_BOOT_REPO $U_BOOT_TAG u-boot
    checkout $KERNEL_REPO $KERNEL_TAG linux
}

build_bootloader() {
    pushd $BUILD_DIR
    make -C opensbi PLATFORM=generic FW_PAYLOAD=y FW_PAYLOAD_PATH="$(pwd)/linux/arch/riscv/boot/Image" -j"$(nproc)"
    make -C u-boot k230_canmv_defconfig
    make -C u-boot -j$(nproc)
    popd
}

build_linux() {
    pushd $BUILD_DIR
    make -C linux k230_evb_linux_enable_vector_defconfig
    make -C linux dtbs -j$(nproc)
    make -C linux -j$(nproc)
    make -C linux modules -j$(nproc)
    popd
}

setup_service() {
    local service=$1
    local runlevel=$2
    local root=$BUILD_DIR/gen/root
    ln -sf /etc/init.d/$1 $root/etc/runlevels/$2/
}

copy_to_root() {
    local root=$BUILD_DIR/gen/root
    mkdir -p $root
    cp -a $STAGE_DIR/* $root
    INSTALL_MOD_PATH=$root make -C $BUILD_DIR/linux modules_install
    make -C $BUILD_DIR/linux/tools/perf V=1 WERROR=0 DESTDIR=$(pwd)/$root/usr/ install
    setup_service sshd default
    setup_service metalog default
    setup_service ntp-client default
    echo 'hostname="gentoo"' > $root/etc/conf.d/hostname
    echo "x1:12345:respawn:/sbin/agetty 115200 console linux" >> $root/etc/inittab
    sed -i -e 's/root:x:/root::/' $root/etc/passwd
    echo "PermitRootLogin yes" >> $root/etc/ssh/sshd_config
    echo "PermitEmptyPasswords yes" >> $root/etc/ssh/sshd_config
    echo "StrictModes yes" >> $root/etc/ssh/sshd_config
    ldconfig -v -r $root
}

copy_to_boot() {
    local boot=$BUILD_DIR/gen/boot
    local root=$BUILD_DIR/gen/root
    mkdir -p $boot
    mkdir -p $boot/dtbs
    cp $BUILD_DIR/linux/arch/riscv/boot/dts/canaan/*.dtb $boot/dtbs
    mkdir -p $boot/extlinux
    cat > $boot/extlinux/extlinux.conf << EOF
DEFAULT gentoo
TIMEOUT 0

LABEL gentoo
    LINUX /vmlinuz-6.12.3
    FDT /dtbs/k230_canmv.dtb
    APPEND root=/dev/mmcblk1p2 rw rootwait rootfstype=ext4 console=ttyS0,115200n8 earlycon=sbi
EOF
    python make-k230-firmware.py -i $BUILD_DIR/u-boot/spl/u-boot-spl.bin -o $BUILD_DIR/u-boot/fn_u-boot-spl.bin
    gzip -fkn9 $BUILD_DIR/u-boot/u-boot.bin
    mkimage -A riscv -C gzip -O u-boot -T firmware -a 0 -e 0 -n uboot \
        -d $BUILD_DIR/u-boot/u-boot.bin.gz $BUILD_DIR/u-boot/ug_u-boot.bin
    gzip -fkn9 $OPENSBI
    mkimage -A riscv -C gzip -O linux -T kernel -a 0 -e 0 -n linux \
        -d $OPENSBI.gz $boot/vmlinuz-6.12.3
}

generate_image() {
    pushd $BUILD_DIR
    rm -fR $BUILD_DIR/tmp
    genimage --config $BASE_DIR/genimage.cfg
    xz -f -T0 -9 gentoo-linux-k1_dev-sdcard.img
    popd
}

checkout_all
build_linux
build_bootloader
copy_to_root
copy_to_boot
generate_image
