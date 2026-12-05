/* xymcu - talk to the XYAuto head-unit MCU on /dev/ttyMT2 (115200 8N1).
 * Frame: 5A A5 LEN PAYLOAD.. CHK   LEN=payload+1, CHK=-(sum payload)&0xFF
 * usage: xymcu listen <seconds>
 *        xymcu send <hex payload> [<hex payload> ...]   (e.g. "05 17" "07 07")
 *        xymcu sendlisten <seconds> <payload> ...        */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <fcntl.h>
#include <unistd.h>
#include <termios.h>
#include <time.h>
#include <sys/select.h>
#define DEV "/dev/ttyMT2"
static int fd;
static double now(void){struct timespec t;clock_gettime(CLOCK_MONOTONIC,&t);return t.tv_sec+t.tv_nsec/1e9;}
static void sendp(const char *hex){
  unsigned char p[64],f[70];int n=0;char *s=strdup(hex),*tok=strtok(s," ,:");
  while(tok&&n<64){p[n++]=strtol(tok,0,16);tok=strtok(0," ,:");}free(s);
  int sum=0;f[0]=0x5A;f[1]=0xA5;f[2]=n+1;for(int i=0;i<n;i++){f[3+i]=p[i];sum+=p[i];}f[3+n]=(-sum)&0xFF;
  write(fd,f,n+4);printf("TX:");for(int i=0;i<n+4;i++)printf(" %02X",f[i]);printf("\n");fflush(stdout);usleep(30000);
}
static void listen_for(double secs){
  unsigned char buf[512];int have=0;double end=now()+secs;
  while(now()<end){fd_set r;FD_ZERO(&r);FD_SET(fd,&r);struct timeval tv={0,200000};
    if(select(fd+1,&r,0,0,&tv)<=0)continue;int k=read(fd,buf+have,sizeof(buf)-have);if(k<=0)continue;have+=k;
    for(;;){int i=0;while(i+1<have&&!(buf[i]==0x5A&&buf[i+1]==0xA5))i++;
      if(i){memmove(buf,buf+i,have-i);have-=i;}
      if(have<3)break;int len=buf[2];if(have<3+len)break;
      int sum=0;for(int j=0;j<len-1;j++)sum+=buf[3+j];int ok=((-sum)&0xFF)==buf[2+len];
      printf("%8.2f RX:",secs-(end-now()));for(int j=3;j<2+len;j++)printf(" %02X",buf[j]);printf("%s\n",ok?"":"  (bad chk)");fflush(stdout);
      memmove(buf,buf+3+len,have-3-len);have-=3+len;}
    if(have>=(int)sizeof(buf))have=0;}
}
int main(int argc,char**argv){
  if(argc<3){fprintf(stderr,"usage: xymcu listen S | send P.. | sendlisten S P..\n");return 2;}
  fd=open(DEV,O_RDWR|O_NOCTTY);if(fd<0){perror(DEV);return 1;}
  struct termios t;tcgetattr(fd,&t);cfmakeraw(&t);cfsetispeed(&t,B115200);cfsetospeed(&t,B115200);t.c_cflag|=CLOCAL|CREAD;t.c_cflag&=~CRTSCTS;tcsetattr(fd,TCSANOW,&t);tcflush(fd,TCIFLUSH);
  if(!strcmp(argv[1],"listen"))listen_for(atof(argv[2]));
  else if(!strcmp(argv[1],"send"))for(int i=2;i<argc;i++)sendp(argv[i]);
  else if(!strcmp(argv[1],"sendlisten")){for(int i=3;i<argc;i++)sendp(argv[i]);listen_for(atof(argv[2]));}
  close(fd);return 0;
}
