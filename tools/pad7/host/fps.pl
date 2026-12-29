# reads a ktrace of class 0x31 and prints how evenly the compositor made frames while something moved
use strict; my($hz)=@ARGV; $hz||=120; my(@t,%cpu,$pt,$pc,$pth,$busy,@busy,$mig,$n);
while(<STDIN>){ next unless /WindowServer/; my @f=split; next unless $f[1]=~/^(\d+):(\d+):([\d.]+)/; my $t=($1*3600+$2*60+$3)*1000;
 my($c)=/\s(31[0-9a-f]{6})\s/ or next; my($th,$cp)=/\s([0-9a-f]+)\s+(\d+)\(/ or next;
 if($c eq '31800300'){ push @t,$t; $pth=$th; push @busy,$busy if defined $busy; $busy=0; $n++ }
 next unless defined $pth && $th eq $pth; if(defined $pt && $t-$pt<0.6){ $busy+=$t-$pt; $cpu{$cp}+=$t-$pt } $mig++ if defined $pc && $pc!=$cp; $pt=$t; $pc=$cp }
my @d=sort{$a<=>$b} grep{$_<40} map{$t[$_]-$t[$_-1]} 1..$#t; exit unless @d; @busy=sort{$a<=>$b}@busy; my $s=0; $s+=$_ for @d; my $p=1000/$hz; my $ok=grep{$_<1.25*$p}@d; my $tot=0; $tot+=$_ for values %cpu;
printf "%d frames moving, %.0f fps, on time %.0f%%, gap median %.1f p90 %.1f ms, busy median %.1f p90 %.1f ms, core moves/frame %.1f, X4 share %.0f%%\n",scalar@d,1000*@d/$s,100*$ok/@d,$d[@d/2],$d[@d*.9],$busy[@busy/2],$busy[@busy*.9],$mig/$n,100*($cpu{7}||0)/($tot||1);
