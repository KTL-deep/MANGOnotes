// SPDX-License-Identifier: GPL-3.0-or-later
// Native test-only CLI consumes exactly the WAV produced by Mango's Android bridge.
#include "tinyasr.h"
#include <stdio.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
static uint32_t le(const unsigned char *p) {return (uint32_t)p[0] | (uint32_t)p[1]<<8 | (uint32_t)p[2]<<16 | (uint32_t)p[3]<<24;}
static void drain(tinyasr_file *f) {const char *v;while ((v=tinyasr_file_next(f))!=NULL)puts(v);}
int main(int argc,char **argv){
  if(argc!=5||tinyasr_version()!=10)return 1;
  FILE *in=fopen(argv[3],"rb");unsigned char h[44];
  if(!in||fread(h,1,44,in)!=44||memcmp(h,"RIFF",4)||memcmp(h+36,"data",4)||le(h+24)!=16000||h[22]!=1||h[34]!=16)return 2;
  uint32_t samples=le(h+40)/2;if(!samples||samples>16000*60*20)return 3;
  char err[512]={0};tinyasr_models *m=tinyasr_load_file(argv[1],argv[2],err,sizeof err);
  if(!m){fputs(err,stderr);return 4;}
  tinyasr_set_threads(m,2);
  tinyasr_file *f=tinyasr_file_new(m,argv[4],4,err,sizeof err);
  if(!f){fputs(err,stderr);tinyasr_free(m);return 5;}
  float floats[16000];unsigned char raw[32000];
  while(samples){
    size_t n=samples<16000?samples:16000;
    if(fread(raw,2,n,in)!=n)return 6;
    for(size_t i=0;i<n;++i)floats[i]=(int16_t)((uint16_t)raw[2*i]|(uint16_t)raw[2*i+1]<<8)/32768.0f;
    tinyasr_file_push(f,floats,n);drain(f);samples-=n;
  }
  tinyasr_file_finish(f);drain(f);tinyasr_file_free(f);tinyasr_free(m);fclose(in);return 0;
}
