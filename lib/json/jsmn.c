#include "jsmn.h"
#include <stdlib.h>
#include <string.h>
#include <stdio.h>

static int add_token(json_token_t *tokens,int capacity,int *count,json_type_t type,int start,int parent)
{
    if(*count>=capacity)return -1;
    int i=(*count)++;tokens[i].type=type;tokens[i].start=start;tokens[i].end=-1;tokens[i].parent=parent;tokens[i].size=0;
    if(parent>=0)tokens[parent].size++;
    return i;
}
int json_parse(const char *s,json_token_t *tokens,int capacity)
{
    int count=0,parent=-1;
    for(int i=0;s[i];){
        char c=s[i];
        if(c==' '||c=='\t'||c=='\r'||c=='\n'||c==':'||c==','){i++;continue;}
        if(c=='{'||c=='['){int t=add_token(tokens,capacity,&count,c=='{'?JSON_OBJECT:JSON_ARRAY,i,parent);if(t<0)return -1;parent=t;i++;continue;}
        if(c=='}'||c==']'){
            if(parent<0)return -1;
            json_type_t expected=c=='}'?JSON_OBJECT:JSON_ARRAY;
            if(tokens[parent].type!=expected)return -1;
            tokens[parent].end=i+1;parent=tokens[parent].parent;i++;continue;
        }
        if(c=='"'){
            int start=++i;while(s[i]){
                if(s[i]=='\\'){if(!s[i+1])return -1;i+=2;continue;}
                if(s[i]=='"')break;
                if((unsigned char)s[i]<0x20)return -1;
                i++;
            }
            if(s[i]!='"')return -1;
            int t=add_token(tokens,capacity,&count,JSON_STRING,start,parent);if(t<0)return -1;
            tokens[t].end=i;i++;continue;
        }
        int start=i;while(s[i]&&s[i]!=','&&s[i]!=']'&&s[i]!='}'&&s[i]!=' '&&s[i]!='\r'&&s[i]!='\n'&&s[i]!='\t')i++;
        if(i==start)return -1;
        int t=add_token(tokens,capacity,&count,JSON_PRIMITIVE,start,parent);if(t<0)return -1;tokens[t].end=i;
    }
    if(parent!=-1)return -1;
    return count;
}
int json_object_get(const char *text,const json_token_t *tokens,int count,int object_index,const char *key)
{
    if(object_index<0||object_index>=count||tokens[object_index].type!=JSON_OBJECT)return -1;
    int i=object_index+1;
    while(i<count&&tokens[i].start<tokens[object_index].end){
        if(tokens[i].parent==object_index&&tokens[i].type==JSON_STRING){
            int key_len=tokens[i].end-tokens[i].start;
            int value=i+1;
            if(value<count&&tokens[value].parent==object_index&&key_len==(int)strlen(key)&&memcmp(text+tokens[i].start,key,(size_t)key_len)==0)return value;
        }
        i++;
    }
    return -1;
}
int json_token_copy(const char *text,const json_token_t *token,char *out,size_t capacity)
{
    if(!token||token->type!=JSON_STRING||!out||capacity==0)return 0;
    size_t n=0;
    for(int i=token->start;i<token->end;i++){
        char c=text[i];
        if(c=='\\'&&i+1<token->end){
            c=text[++i];
            switch(c){case '"':case '\\':case '/':break;case 'b':c='\b';break;case 'f':c='\f';break;case 'n':c='\n';break;case 'r':c='\r';break;case 't':c='\t';break;default:return 0;}
        }
        if(n+1>=capacity)return 0;out[n++]=c;
    }
    out[n]='\0';return 1;
}
int json_token_int(const char *text,const json_token_t *token,int *value)
{
    if(!token||token->type!=JSON_PRIMITIVE||!value)return 0;
    char buf[24];int n=token->end-token->start;if(n<=0||n>=(int)sizeof(buf))return 0;
    memcpy(buf,text+token->start,(size_t)n);buf[n]='\0';char *end=NULL;long v=strtol(buf,&end,10);if(!end||*end||v<-2147483647L||v>2147483647L)return 0;*value=(int)v;return 1;
}
int json_token_float(const char *text,const json_token_t *token,float *value)
{
    if(!token||token->type!=JSON_PRIMITIVE||!value)return 0;
    char buf[32];int n=token->end-token->start;if(n<=0||n>=(int)sizeof(buf))return 0;
    memcpy(buf,text+token->start,(size_t)n);buf[n]='\\0';char *end=NULL;float v=strtof(buf,&end);if(!end||*end||v!=v||v>100000.0f||v< -100000.0f)return 0;*value=v;return 1;
}
int json_token_bool(const char *text,const json_token_t *token,int *value)
{
    if(!token||token->type!=JSON_PRIMITIVE||!value)return 0;
    int n=token->end-token->start;
    if(n==4&&memcmp(text+token->start,"true",4)==0){*value=1;return 1;}
    if(n==5&&memcmp(text+token->start,"false",5)==0){*value=0;return 1;}
    return 0;
}
int json_escape(const char *input,char *output,size_t capacity)
{
    size_t n=0;if(!capacity)return 0;
    for(size_t i=0;input[i];i++){
        const char *escape=NULL;char c=input[i];
        switch(c){case '"':escape="\\\"";break;case '\\':escape="\\\\";break;case '\n':escape="\\n";break;case '\r':escape="\\r";break;case '\t':escape="\\t";break;default:break;}
        if(escape){size_t m=strlen(escape);if(n+m>=capacity)return 0;memcpy(output+n,escape,m);n+=m;}
        else{if((unsigned char)c<0x20||n+1>=capacity)return 0;output[n++]=c;}
    }
    output[n]='\0';return (int)n;
}
