#!/usr/bin/perl
# inetd-style wrapper (kept from legacy): fork per connection, drop to the player uid, 500s shell.
use Socket;
$port = 10001;
@exec = ("timeout", "-k", "5", "500", "setpriv", "--reuid=fd", "--regid=fd", "--init-groups",
         "--inh-caps=-all", "--", "/bin/sh");
socket(SERVER, PF_INET, SOCK_STREAM, 6);
setsockopt(SERVER, SOL_SOCKET, SO_REUSEADDR, pack("l", 1));
bind(SERVER, sockaddr_in($port, INADDR_ANY)) or die "bind: $!";
listen(SERVER, SOMAXCONN);
$SIG{"CHLD"} = "IGNORE";
$| = 1;
print "fd: listening on $port\n";
while ($addr = accept CLIENT, SERVER) {
    ($cport, $packed_ip) = sockaddr_in($addr);
    print "fd: connect from " . inet_ntoa($packed_ip) . ":$cport\n";
    # Legacy bug fixed here: `fork || do {...}` treats a FAILED fork (undef, e.g. pids_limit hit)
    # as the child, so PID 1 itself exec'd the player shell and the service died with it.
    my $pid = fork;
    if (!defined $pid) { print "fd: fork failed ($!), dropping connection\n"; close CLIENT; next; }
    $pid == 0 and do {
        close SERVER;
        open STDIN,  "<&CLIENT";
        open STDOUT, ">&CLIENT";
        open STDERR, ">&CLIENT";
        close CLIENT;
        $| = 1;
        print "=== [ FD Shell ] Mommy! what is a file descriptor in Linux? (500s) ===\n";
        chdir "/home/fd";
        exec @exec;
        exit 0;
    };
    close CLIENT;
}
