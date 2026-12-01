local j=require('cjson');local d={ok=true};d[arg[1] or 'content']=io.read('*a');io.write(j.encode(d))
