# ubuntu image auto generation script

## Key features

### 1. Support multi types of ubuntu image generation/configuration
1) Install Ubuntu image from iso installation package
2) install/run image(img/hdd image) in qemu to customerize the image
3) With chroot to customerize image in host

### 2. Configure ubuntu image in installation and customerize image in script
1) Add configuration in user-data(in section packages). It will install the package in ubuntu installation
2) Add configuration in param.json (server/package or desktop/package). The section follows the iso file name: a name containing server uses server, a name containing desktop uses desktop. It will install the package after ubuntu installation
3) Add customerized tools. Such as it can install resize tool in image
4) Add customerized configuation in script

### 3. Configure ubuntu image in rootfs update
1) It can configure OS image in host. Such as it can change hostname of the image
2) It can copy file/package from host to OS image. The same action as in host
3) With network support in host, it can install/update packages to OS image in host

## Sample guides to customerized package

### 1. add customerized package in ubuntu installation
add customerized package in user-data file "packages". It will install the package in ubuntu installation. It is preferable solution to customerize image installation.

### 2. add customerized package after ubuntu installation
add customerized package in param.json "package". It will install the package in host with chroot after ubuntu installation.

## Sample command guides
### 1. help for command guids:
    ./build-image.sh -h

### 2. build image from ubuntu iso image:
    ./build-image.sh -f ubuntu-24.04.4-live-server-amd64.iso -b
  download ubuntu-24.04.4-live-server-amd64.iso to current path
  The installer uses a 32G scratch disk. After installation the image is shrunk to the rootfs size plus 1GB of free space.

### 3. run the built image with qemu
    ./build-image.sh -f amd-diag-ubuntu-server.img -u
  It will run the image with qemu. It has network support in qemu. Then it can customerize ubuntu configuration and install/uninstall packages in qemu.

### 4. rootfs update
  mount image to host:

    ./build-image.sh -f amd-diag-ubuntu-server.img -r 1
  It will mount the image's rootfs to temp/rootfs. At the same time, it mount host's running device file (/dev, /proc) to target image (temp/rootfs)
  It can copy host's files to temp/rootfs. Then the copied files will be put into the image.
  With image file(-f), it will copy image file to generated image. Such as above command and hostname=diag-srdc-ubuntu, it will copy amd-ubuntu.img to diag-srdc-ubuntu.img. All later operations are in diag-srdc-ubuntu.img

  With chroot, it can customerize image configuation in host. Such as it can install kernel/package the same as qemu or real image.

  command to enter chroot:    __chroot temp/rootfs__

  Then later command will be run in the target image, not in host. It can install/customerize package and configuation to the target image.

  command to exit chroot:     __exit__

  After customerized the image in host, it should umount host file system in target image:

    ./build-image.sh -r 0

## Some tips
1. As it needs to run in qemu, please run it in ubuntu desktop. As it need to operate virtual file system, please run it with root
2. The ubuntu image's user is "ubuntu" and "root". The default password is "123"
3. The finished image size follows the installed rootfs, plus 1GB of free space. It is not set in param.json. On first boot, resize_partition.sh grows the rootfs to the target disk
4. The generated image file name is the host name plus server or desktop. Such as host name amd-diag-ubuntu and a server iso, the generated image file will be amd-diag-ubuntu-server.img
5. write OS image to disk (bs=block size. 512 or 4096. The legacy block size or no __bs__ in command is 512):

   __dd if=amd-diag-ubuntu-server.img of=/dev/sdb bs=4096 status=progress__
6. As the image should support running in qemu, the installed image's disk will have 3 partitions: bios_grub, boot/efi and rootfs. The first partition bios_grub(1MB) is for installation and run image in qemu. In general the installed image has 2 partitions(boot/efi and rootfs). Both 2 and 3 partitions image can be handled with the script
