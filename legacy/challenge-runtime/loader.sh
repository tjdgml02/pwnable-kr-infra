#!/bin/bash
secret_dir=`mktemp -d --tmpdir=/tmp`

mount -n -o size=50m -t tmpfs tmpfs $secret_dir
cp /fd `echo $secret_dir`
cp /fd.c `echo $secret_dir`
cp /home/fd/flag `echo $secret_dir`
chown -R fd_pwn:fd_pwn `echo $secret_dir`
chmod 111 /tmp
chmod 777 `echo $secret_dir`
chmod 2755 `echo $secret_dir`/fd
cd `echo $secret_dir`
timeout --preserve-status -k 5s 500s su fd -c /bin/sh

cd /
umount -f $secret_dir 2>/dev/null
rm -rf $secret_dir 2>/dev/null
