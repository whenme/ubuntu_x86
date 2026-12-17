#!/usr/bin/env bash

TempPath=temp
RootfsPath=$TempPath/rootfs
DownloadPath=$TempPath/download

SeedFile=seed.iso
UsrDataFile=user-data
MetaDataFile=meta-data
ImageFile=ubuntu.img
# Sparse disk the installer writes to. The finished image is shrunk to the rootfs.
InstallDiskSize=32G
# Free space left in the rootfs when the image is shrunk, in MB.
RootfsMarginMb=1024

function help_usage()
{
    echo "command guide:"
    echo "  build-image.sh -f filename -b -u -r 1/0 -k 5.17 -h"
    echo "    -f|--file:          install(.iso)/image(.img, .hdd) file"
    echo "    -b|--build:         build ubuntu image"
    echo "    -r|--rootfs_update: rootfs update manually. 1-mount rootfs, 0-umount rootfs"
    echo "    -u|--run:           run image with qemu"
    echo "    -k|--kernel_update: update local kernel version"
    echo "    -h|--help:          help"
    echo #empty line
    echo "modify parameters defined in param.json before run with root"
    echo "The image is shrunk to the installed rootfs plus ${RootfsMarginMb}MB free space"
    echo "The generated image file name is {hostname}-server.img or {hostname}-desktop.img"
    echo #empty line
    echo "rootfs_update: update/configure rootfs manually with chroot. mounted rootfs path: temp/rootfs"
    echo "  mount rootfs:            build-image.sh -f ubuntu.img -r 1"
    echo "  chroot to target image:  chroot temp/rootfs"
    echo "  All later commands will be in target image. Such as it can install package or update kernel"
    echo "  exit chroot:             exit"
    echo "  Then it will return to host system"
    echo "  umount rootfs:           build-image.sh -r 0"
}

function exit_with_error()
{
    echo "${1}..."
    exit 1
}

function chroot_command()
{
    local cmd=$1
    echo "chroot_command: $cmd"
    chroot $RootfsPath /bin/bash -c "$cmd"
}

#param: $1: 1-mount, 0-umount
function mount_running_system()
{
    if [ $1 -ne 0 ]; then
        echo "mount_running_system: mount"
        mkdir -p $RootfsPath/proc $RootfsPath/sys $RootfsPath/dev/pts
        mount -t proc  /proc $RootfsPath/proc
        mount -t sysfs /sys  $RootfsPath/sys
        mount -o bind  /dev  $RootfsPath/dev
        mount -o bind  /dev/pts $RootfsPath/dev/pts
    else
        echo "mount_running_system: umount"
        if mountpoint -q $RootfsPath/proc; then
            umount $RootfsPath/proc
        fi
        if mountpoint -q $RootfsPath/sys; then
            umount -l $RootfsPath/sys
        fi
        if mountpoint -q $RootfsPath/dev/pts; then
            umount $RootfsPath/dev/pts
        fi
        if mountpoint -q $RootfsPath/dev; then
            umount $RootfsPath/dev
        fi
    fi
}

function init_build_param()
{
    local jsonfile=param.json

    local pkgName=$(dpkg-query -s jq |grep install)
    [ -z "$pkgName" ] && apt-get install -y jq

    ParamKernelVersion=$(jq -r -c .common.kernel_version $jsonfile)

    ParamDefaultUser=$(jq -r -c .common.default_user $jsonfile)
    [[ $ParamDefaultUser == "null" ]] && ParamDefaultUser="ubuntu"

    ParamTimezone=$(jq -r -c .common.timezone $jsonfile)
    [[ $ParamTimezone == "null" ]] && ParamTimezone="Etc/UTC"

    ParamDefaultPassword=$(jq -r -c .common.default_password $jsonfile)
    [[ $ParamDefaultPassword == "null" ]] && ParamDefaultUser="123"

    #image file name is host name
    ParamHostname=$(jq -r -c .common.hostname $jsonfile)
    [[ $ParamHostname == "null" ]] && ParamHostname=$ParamDefaultUser
    ImageFile=$ParamHostname.img

    ParamGrubCmd=$(jq -r -c .common.grub_cmd_default $jsonfile)
    [[ $ParamGrubCmd == "null" ]] && ParamGrubCmd="quiet splash"

    #create temp directory
    [ ! -d $RootfsPath ] && mkdir -p $RootfsPath

    #install required packages
    local pkgName=$(dpkg-query -s qemu-system-x86 |grep install)
    [ -z "$pkgName" ] && apt-get install -y qemu-system-x86
    pkgName=$(dpkg-query -s kpartx |grep install)
    [ -z "$pkgName" ] && apt-get install -y kpartx
    pkgName=$(dpkg-query -s cloud-image-utils |grep install)
    [ -z "$pkgName" ] && apt-get install -y cloud-image-utils
    pkgName=$(dpkg-query -s parted |grep install)
    [ -z "$pkgName" ] && apt-get install -y parted
    pkgName=$(dpkg-query -s gdisk |grep install)
    [ -z "$pkgName" ] && apt-get install -y gdisk
    pkgName=$(dpkg-query -s e2fsprogs |grep install)
    [ -z "$pkgName" ] && apt-get install -y e2fsprogs
}

function init_image_env()
{
    [ ! -f $ImageFile ] && exit_with_error "ubuntu image $ImageFile is not exist"

    echo "losetup for loop device"
    local loopdev=$(losetup -f)     #get available loop device
    [[ -z $loopdev ]] && exit_with_error "cannot found available loop device"
    losetup $loopdev $ImageFile

    echo "parse partition table"
    kpartx -av $loopdev
    #waiting available
    sleep 1s

    echo "mount rootfs"
    if [ -a /dev/mapper/$(basename $loopdev)p3 ]; then
        #installed image with 3 partitions. p3 for rootfs and p2 for efi
        mount -t ext4 /dev/mapper/$(basename $loopdev)p3 $RootfsPath
        mount -t vfat /dev/mapper/$(basename $loopdev)p2 $RootfsPath/boot/efi
    else
        #image with 2 partitions (efi + rootfs)
        local mapdev=$(ls /dev/mapper | grep $(basename $loopdev) |grep p2)
        if [[ "$mapdev" =~ "p2" ]]; then  #included p2
            # it is /dev/loopx/p2 and p1
            mount -t ext4 /dev/mapper/$(basename $loopdev)p2 $RootfsPath
            mount -t vfat /dev/mapper/$(basename $loopdev)p1 $RootfsPath/boot/efi
        else
            mount -t ext4 /dev/mapper/$(basename $loopdev)p1 $RootfsPath
            mount -t vfat /dev/mapper/$mapdev $RootfsPath/boot/efi
        fi
    fi

    #for network issue, copy host resolv.conf to image. fix it when bug
    [ -L $RootfsPath/etc/resolv.conf ] && rm -rf $RootfsPath/etc/resolv.conf
    cp -L /etc/resolv.conf $RootfsPath/etc/resolv.conf

    mount_running_system 1
}

function close_image_env()
{
    [ ! -f $ImageFile ] && exit_with_error "ubuntu image $ImageFile is not exist"

    #umount download path
    if mountpoint -q $RootfsPath/opt/download; then
        umount $RootfsPath/opt/download
    fi
    rm -rf $RootfsPath/opt/download

    mount_running_system 0

    echo "umount rootfs"
    umount $RootfsPath/boot/efi
    umount $RootfsPath

    echo "umount and remove loop device"
    #find loop device as it can be mounted manually
    local loopdev=$(losetup -l |grep $ImageFile | awk '{print $1}')
    if [ -n "$loopdev" ]; then
        kpartx -dv $loopdev
        losetup -d $loopdev
    fi

    #remove temp directories
    rm -rf $RootfsPath/dev $RootfsPath/sys $RootfsPath/proc $RootfsPath/opt
}

function update_kernel()
{
    #when no kernel verison defined, skip
    if [ -z $ParamKernelVersion ]; then
        echo "kernel version is not set"
        return
    fi

    local download_addr=https://kernel.ubuntu.com/mainline/
    local version=v$ParamKernelVersion/

    [ ! -d $DownloadPath ] && mkdir -p $DownloadPath
    #mount host download path to target /opt/download
    mkdir -p $RootfsPath/opt/download
    mount -t none $DownloadPath $RootfsPath/opt/download -o bind

    #it will download index.html
    wget -P $DownloadPath $download_addr$version
    [ ! -f $DownloadPath/index.html ] && exit_with_error "$download_addr$version have no index.html. please check"

    local filename
    local htmltxt=$(grep -r amd $DownloadPath/index.html |grep deb |grep linux)
    for filename in $htmltxt; do
        filename=${filename#*\"}     #delete left of "
        filename=${filename%\"*}     #delete right of "
        onlyfile=${filename##*/}     #delete left of /
        if [[ $filename =~ "/" ]] && [ ! -f $DownloadPath/$onlyfile ]; then
            wget -c -t 0 -P $DownloadPath $download_addr$version$filename
            [[ $? != 0 ]] && exit_with_error "failed to download $filename"
        fi
    done

    [ -f $DownloadPath/index.html ] && rm -f $DownloadPath/index.html

    #install kernel
    if [ $1 -eq 0 ]; then #image kernel
        echo "update image kernel to version v$ParamKernelVersion"
        chroot_command "dpkg -i /opt/download/*.deb"
        chroot_command "apt-get clean"
        chroot_command "update-grub"
    else #local kernel
        echo "update local kernel to version v$ParamKernelVersion"
        dpkg -i $DownloadPath/*.deb
        apt-get clean
        update-grub
    fi
}

function configure_os_image()
{
    # tool/ scripts are copied only into an ubuntu server image
    if [ "$ParamOsType" != "server" ]; then
        echo "skip tool files for ubuntu $ParamOsType"
        return
    fi

    local resizeFile=resize_partition.sh
    if [ -f tool/$resizeFile ]; then
        cp tool/$resizeFile $RootfsPath/lib/modules
        chmod 777 $RootfsPath/lib/modules/$resizeFile

        #resize disk in startup
        echo "#!/bin/sh" > $RootfsPath/etc/rc.local
        echo "/lib/modules/$resizeFile" >> $RootfsPath/etc/rc.local
        echo "exit 0" >> $RootfsPath/etc/rc.local
        chmod 777 $RootfsPath/etc/rc.local
    fi

    local serviceFile=$RootfsPath/lib/systemd/system/rc-local.service
    if [ -f $serviceFile ]; then
        local installTxt=$(grep -r Install $serviceFile)
        if [ -z "$installTxt" ]; then #add when 'Install' not exist
            echo "" >> $serviceFile
            echo "[Install]" >> $serviceFile
            echo "WantedBy=multi-user.target" >> $serviceFile
            echo "Alias=rc-local.service" >> $serviceFile
        fi

        chroot_command "ln -s /lib/systemd/system/rc-local.service /etc/systemd/system/rc-local.service"
    fi

    local kernelUpdateFile=ubuntu-mainline-kernel.sh
    if [ -f tool/$kernelUpdateFile ]; then
        cp tool/$kernelUpdateFile $RootfsPath/usr/local/bin
        chmod 777 $RootfsPath/usr/local/bin/$kernelUpdateFile
    fi
}

function configure_ubuntu()
{
    #install customized package
    chroot_command "apt-get clean"
    chroot_command "apt-get install -y $ParamPackage"
    chroot_command "apt-get clean"
    chroot_command "apt-get autoremove"

    echo "set root and default user with passwd ..."
    chroot_command "useradd -m -G audio,lp,cdrom -s /bin/bash $ParamDefaultUser"
    chroot_command "(echo $ParamDefaultPassword;echo $ParamDefaultPassword;) | passwd $ParamDefaultUser >/dev/null 2>&1"
    chroot_command "(echo $ParamDefaultPassword;echo $ParamDefaultPassword;) | passwd root >/dev/null 2>&1"

    #set hostname
    chroot_command "echo $ParamHostname > /etc/hostname"

    #ssh enable root login
    local context="PermitRootLogin yes"
    chroot_command "sed -i 's/.*PermitRootLogin.*/$context/' /etc/ssh/sshd_config"

    #grub cmdlind
    context="GRUB_CMDLINE_LINUX_DEFAULT=\"$ParamGrubCmd\""
    chroot_command "sed -i 's/.*GRUB_CMDLINE_LINUX_DEFAULT.*/$context/' /etc/default/grub"

    #remove GRUB_CMDLINE_LINUX_DEFAULT in cloudimg-settings
    local cloud_cmd_file=$RootfsPath/etc/default/grub.d/50-cloudimg-settings.cfg
    [ -f $cloud_cmd_file ] && sed -i '/GRUB_CMDLINE_LINUX_DEFAULT/d' $cloud_cmd_file

    configure_os_image
}

#param: $1: 1-mount, 0-umount
function handle_rootfs()
{
    if [ $1 -ne 0 ]; then
        init_image_env
    else
        close_image_env
    fi
}

function handle_input_file()
{
    local fileName=$1
    [ ! -f $fileName ] && exit_with_error "file $fileName not exist. Please download it"

    local extension=${fileName##*.}
    if [ "$extension" == "xz" ]; then
        exit_with_error "preinstalled .xz image is not supported. Use an .iso installer or an .img/.hdd image"
    elif [ "$extension" == "img" ] || [ "$extension" == "hdd" ]; then #img file, no decompress
        if [ "$fileName" != "$ImageFile" ]; then
            cp -f $fileName $ImageFile
        fi
        BuildType=img
        echo "input file $fileName, image file $ImageFile"
    elif [ "$extension" == "iso" ]; then #iso file, install image
        IsoFileName=$fileName
        BuildType=iso
        detect_os_type_from_iso "$fileName"
    fi
}

# server or desktop comes from the iso file name, not param.json
function detect_os_type_from_iso()
{
    local name=$(basename "$1")
    local lower=$(echo "$name" | tr '[:upper:]' '[:lower:]')

    if [[ $lower == *server* ]]; then
        ParamOsType=server
    elif [[ $lower == *desktop* ]]; then
        ParamOsType=desktop
    else
        exit_with_error "iso file name must contain server or desktop: $name"
    fi

    echo "iso $name is ubuntu $ParamOsType"
    ImageFile=${ParamHostname}-${ParamOsType}.img
    echo "output image file $ImageFile"
    ParamPackage=$(jq -r -c .$ParamOsType.package param.json)
    [[ $ParamPackage == "null" ]] && ParamPackage=""
}

function install_iso_image()
{
    [ ! -f $IsoFileName ] && exit_with_error "iso file not exist"
    [ ! -f $UsrDataFile ] && exit_with_error "user-data not exist"

    [ ! -f $MetaDataFile ] && touch $MetaDataFile

    [ -f $ImageFile ] && rm -f $ImageFile
    # Sparse scratch disk. shrink_image_to_rootfs sets the final size.
    truncate -s $InstallDiskSize $ImageFile

    [ -f $SeedFile ] && rm $SeedFile
    cloud-localds $SeedFile $UsrDataFile $MetaDataFile

    #run the install
    kvm -no-reboot -m 2048 \
        -drive file=$ImageFile,format=raw,cache=none,if=virtio \
        -drive file=$SeedFile,format=raw,cache=none,if=virtio \
        -cdrom $IsoFileName \
        -netdev user,id=net0 -device virtio-net-pci,netdev=net0

    [ -f $MetaDataFile ] && rm -f $MetaDataFile
    [ -f $SeedFile ] && rm -f $SeedFile
}

function release_loop()
{
    local loopdev=$1
    [ -z "$loopdev" ] && return
    if losetup "$loopdev" >/dev/null 2>&1; then
        kpartx -dv "$loopdev" >/dev/null 2>&1
        losetup -d "$loopdev"
    fi
}

# Shrink the image so it holds the installed rootfs plus RootfsMarginMb free space.
# The rootfs must be the last partition. Called after the image is unmounted.
# Ubuntu 24.04+ rootfs uses ext4 orphan_file, so the host e2fsprogs must be >= 1.47.
function shrink_image_to_rootfs()
{
    echo "shrink image to installed rootfs size..."
    [ ! -f "$ImageFile" ] && exit_with_error "ubuntu image $ImageFile is not exist"

    local e2fs_ver
    e2fs_ver=$(e2fsck -V 2>&1 | awk 'NR==1 {print $2}')
    if ! dpkg --compare-versions "$e2fs_ver" ge 1.47.0 2>/dev/null; then
        exit_with_error "e2fsck $e2fs_ver cannot shrink Ubuntu 24.04+ rootfs (orphan_file); need e2fsprogs >= 1.47"
    fi

    local loopdev=$(losetup -f)
    [[ -z $loopdev ]] && exit_with_error "cannot found available loop device"
    losetup "$loopdev" "$ImageFile"
    kpartx -av "$loopdev"
    sleep 1

    local mapbase=$(basename "$loopdev")
    local rootpart=""
    local part fstype
    for part in /dev/mapper/${mapbase}p*; do
        [ -b "$part" ] || continue
        fstype=$(blkid -c /dev/null -o value -s TYPE "$part" 2>/dev/null || true)
        if [ "$fstype" = "ext4" ]; then
            rootpart=$part
        fi
    done
    if [ -z "$rootpart" ]; then
        release_loop "$loopdev"
        exit_with_error "cannot find ext4 rootfs partition"
    fi

    local lastpart=$(ls -1 /dev/mapper/${mapbase}p* | sort -V | tail -1)
    if [ "$rootpart" != "$lastpart" ]; then
        release_loop "$loopdev"
        exit_with_error "rootfs $rootpart is not the last partition"
    fi

    local partnum=${rootpart##*p}
    echo "shrink rootfs $rootpart (partition $partnum)"

    e2fsck -f -y "$rootpart"
    local fsck_rc=$?
    if [ $fsck_rc -ge 4 ]; then
        release_loop "$loopdev"
        exit_with_error "e2fsck failed on $rootpart (exit $fsck_rc)"
    fi

    local min_line min_blocks block_size current_blocks
    min_line=$(resize2fs -P "$rootpart" 2>&1)
    echo "$min_line"
    min_blocks=$(echo "$min_line" | awk '/Estimated minimum size/{print $NF}')
    block_size=$(tune2fs -l "$rootpart" | awk '/Block size:/{print $3}')
    current_blocks=$(tune2fs -l "$rootpart" | awk '/Block count:/{print $3}')
    if [ -z "$min_blocks" ] || [ -z "$block_size" ] || [ -z "$current_blocks" ]; then
        release_loop "$loopdev"
        exit_with_error "failed to read rootfs size"
    fi

    local margin_blocks=$(( RootfsMarginMb * 1024 * 1024 / block_size ))
    local target_blocks=$(( min_blocks + margin_blocks ))
    if [ "$target_blocks" -ge "$current_blocks" ]; then
        echo "rootfs already has less than ${RootfsMarginMb}MB free, skip shrink"
        release_loop "$loopdev"
        return
    fi

    echo "shrink rootfs from $current_blocks to $target_blocks blocks"
    if ! resize2fs "$rootpart" "$target_blocks"; then
        release_loop "$loopdev"
        exit_with_error "resize2fs failed"
    fi

    # resize2fs may round the requested size
    local blocks fs_bytes
    blocks=$(tune2fs -l "$rootpart" | awk '/Block count:/{print $3}')
    block_size=$(tune2fs -l "$rootpart" | awk '/Block size:/{print $3}')
    fs_bytes=$(( blocks * block_size ))

    # Partition maps must be gone before the partition table is rewritten.
    kpartx -dv "$loopdev"
    sleep 1

    local sector=512
    local align_s=2048
    local start_s old_end fs_sectors end_incl fs_last
    start_s=$(parted -m "$loopdev" unit s print | awk -F: -v n="$partnum" '$1==n {gsub(/s/,"",$2); print $2}')
    old_end=$(parted -m "$loopdev" unit s print | awk -F: -v n="$partnum" '$1==n {gsub(/s/,"",$3); print $3}')
    if [ -z "$start_s" ] || [ -z "$old_end" ]; then
        release_loop "$loopdev"
        exit_with_error "failed to read partition $partnum"
    fi

    fs_sectors=$(( (fs_bytes + sector - 1) / sector ))
    fs_last=$(( start_s + fs_sectors - 1 ))
    end_incl=$(( (fs_last + align_s) / align_s * align_s ))

    parted ---pretend-input-tty "$loopdev" unit s resizepart "$partnum" "${end_incl}s" <<EOF
yes
EOF
    if [ $? -ne 0 ]; then
        release_loop "$loopdev"
        exit_with_error "failed to shrink partition $partnum"
    fi

    local got_end
    got_end=$(parted -m "$loopdev" unit s print | awk -F: -v n="$partnum" '$1==n {gsub(/s/,"",$3); print $3}')
    if [ -z "$got_end" ] || [ "$got_end" -lt "$fs_last" ] || [ "$got_end" -ge "$old_end" ]; then
        release_loop "$loopdev"
        exit_with_error "partition shrink did not apply (end sector ${got_end:-none})"
    fi

    # One extra 1MB holds the backup GPT after the last partition.
    local img_bytes=$(( (got_end + 1 + align_s) * sector ))
    sync
    release_loop "$loopdev"
    truncate -s "$img_bytes" "$ImageFile"

    loopdev=$(losetup -f)
    [[ -z $loopdev ]] && exit_with_error "cannot found available loop device"
    losetup "$loopdev" "$ImageFile"
    if ! sgdisk -e "$loopdev"; then
        release_loop "$loopdev"
        exit_with_error "failed to rewrite the backup GPT"
    fi
    release_loop "$loopdev"

    echo "image shrunk to $(( img_bytes / 1024 / 1024 ))MB"
}

function build_image()
{
    if [ "$BuildType" == "iso" ]; then
        echo "build ubuntu with iso image..."
        install_iso_image
    fi

    init_image_env
    configure_ubuntu
    #update image kernel
    update_kernel 0
    close_image_env
    shrink_image_to_rootfs
    echo "end of building ubuntu!"
}

init_build_param
#main function
while [[ $# -gt 0 ]]; do
    case $1 in
        -h|--help)
            help_usage
            exit 0
            ;;
        -r|--rootfs_update) #update rootfs with chroot
            handle_rootfs $2
            shift 2
            ;;
        -f|--file)         #img/iso file
            handle_input_file $2
            shift 2
            ;;
        -u|--run)          #run installed image with qemu
            kvm -no-reboot -m 2048 -drive file=$ImageFile,format=raw,cache=none,if=virtio -k en-US
            shift
            ;;
        -k|--kernel_update)
            ParamKernelVersion=$2
            #update local kernel
            update_kernel 1
            shift 2
            ;;
        *)
            build_image
            shift
            ;;
    esac
done
